// Copyright 2026 Coralogix Ltd.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

final class RumReplayAdapter: @unchecked Sendable {

    let engine: CaptureEngine
    private weak var recorder: Recorder?

    struct Window { let id: String; let creationTime: Int; let startedAt: Int }

    private let lock = NSLock()
    private var gateOpen: Bool
    private var active = false
    private var windows: [Window]
    private var lastSeen = Int.min
    private var maxSessionAgeMs: Int?
    private var snapshotInstants: [String: Int] = [:]
    private var reserved: [Int: (window: Window, serial: Int)] = [:]

    private let delivering = NSRecursiveLock()
    private var bytes: [(id: String, mimeType: String, data: Data, arrival: ReplaySession, loose: Bool)] = []

    private let clock: () -> Int
    private let framework: String
    private let subFramework: String?
    private let hostSink: (ReplayEnvelope) -> Void
    private let slotSink: (SlotEnvelope) -> Void
    private let resources: ResourceSink
    private let unattributed: () -> Void
    private let onStopped: @MainActor () -> Void
    private var cancel: (() -> Void)?

    @MainActor init(
        recorder: Recorder, gateOpen: Bool, clock: @escaping () -> Int,
        framework: String, subFramework: String?,
        hostSink: @escaping (ReplayEnvelope) -> Void, slotSink: @escaping (SlotEnvelope) -> Void,
        resources: ResourceSink, unattributed: @escaping () -> Void,
        onStopped: @escaping @MainActor () -> Void
    ) {
        self.engine = recorder.engine
        self.recorder = recorder
        self.gateOpen = gateOpen
        self.clock = clock
        self.windows = []
        self.framework = framework
        self.subFramework = subFramework
        self.hostSink = hostSink
        self.slotSink = slotSink
        self.resources = resources
        self.unattributed = unattributed
        self.onStopped = onStopped
        cancel = engine.subscribe { [weak self] in self?.captured($0) }
    }

    deinit { cancel?() }

    func startRecording() {
        let go = lock.withLock { gateOpen = true; return active }
        if go { engine.start() }
    }

    func stopRecording() {
        lock.withLock { gateOpen = false }
        engine.stop()
    }

    func isRecording() -> Bool { lock.withLock { gateOpen && active } }
    var isGateOpen: Bool { lock.withLock { gateOpen } }

    func setActive(_ on: Bool) { lock.withLock { active = on } }

    @MainActor func open(_ id: String, creationTime: Int) {
        let at = clock()
        let rotated = lock.withLock { () -> Bool in
            if windows.last?.id == id { return false }
            let next = lastSeen == .max ? .max : lastSeen + 1
            windows.append(Window(id: id, creationTime: creationTime, startedAt: max(at, next)))
            return true
        }
        if rotated { engine.requestKeyframe() }
    }

    func reserve(_ capture: Int, _ timestamp: Int) {
        guard let w = file(timestamp) else { return }
        let serial = SessionSerials.next(w.id)
        lock.withLock { reserved[capture] = (w, serial) }
    }

    private func take(_ capture: Int?, _ timestamp: Int) -> (window: Window, serial: Int)? {
        guard let capture else { return file(timestamp).map { ($0, SessionSerials.next($0.id)) } }
        return lock.withLock { reserved.removeValue(forKey: capture) }
    }

    func handle(_ event: RecorderEvent, capture: Int? = nil, arrival: ReplaySession) {
        delivering.lock()
        defer { delivering.unlock() }
        switch event {
        case .resource(let id, let mimeType, let data):
            let loose = Thread.isMainThread
            if loose, !bytes.contains(where: \.loose) { DispatchQueue.main.async { [weak self] in self?.writeBytes(looseOnly: true) } }
            bytes.append((id, mimeType, data, arrival, loose))
        case .record(let record):
            guard let (w, serial) = take(capture, record.timestamp) else { return writeBytes() }
            writeBytes(under: w)
            var envelope = ReplayEnvelope(sessionId: w.id, framework: framework, records: [record], subFramework: subFramework,
                                          sessionCreationTime: w.creationTime)
            envelope.serials = [serial]
            hostSink(envelope)
        case .snapshot(let handle, let records):
            let instant = records.first?.timestamp ?? clock()
            lock.withLock { snapshotInstants[handle] = instant }
            guard let w = file(instant) else { return }
            writeBytes(under: w)
            hostSink(ReplayEnvelope(sessionId: w.id, framework: framework, records: records, subFramework: subFramework,
                                    screenshotId: handle, sessionCreationTime: w.creationTime))
        case .snapshotSlot(let handle, let slotId, let format, let records):
            guard let w = file(lock.withLock({ snapshotInstants[handle] }) ?? clock()) else { return }
            writeBytes(under: w)
            slotSink(SlotEnvelope(sessionId: w.id, slotId: slotId, format: format, records: records,
                                  screenshotId: handle, sessionCreationTime: w.creationTime))
        case .slotRecord(let slotId, let format, let record, let timestamp):
            guard case .object(var o) = record, let (w, serial) = take(capture, timestamp) else { return writeBytes() }
            writeBytes(under: w)
            o["serial"] = .int(serial)
            slotSink(SlotEnvelope(sessionId: w.id, slotId: slotId, format: format, records: [.object(o)],
                                  sessionCreationTime: w.creationTime))
        case .started:
            writeBytes()
        case .stopped:
            writeBytes()
            MainActor.assumeIsolated { onStopped() }
        }
    }

    func writeBytes(under w: Window? = nil, looseOnly: Bool = false) {
        delivering.lock()
        defer { delivering.unlock() }
        guard !bytes.isEmpty else { return }
        let waiting = looseOnly ? bytes.filter(\.loose) : bytes
        bytes = looseOnly ? bytes.filter { !$0.loose } : []
        for b in waiting {
            let session = w.map { ReplaySession(id: $0.id, creationTime: $0.creationTime) } ?? b.arrival
            guard !session.id.isEmpty else { continue }
            withImageSession(session) { resources.write(hash: b.id, mimeType: b.mimeType, bytes: b.data) }
        }
    }

    private func captured(_ event: RecorderEvent) {
        let at: Int
        switch event {
        case .record(let r): at = r.timestamp
        case .slotRecord(_, _, _, let t): at = t
        case .snapshot(let handle, let rs):
            guard let t = rs.first?.timestamp else { return }
            at = t
            lock.withLock { snapshotInstants[handle] = t }
        default: return
        }
        lock.withLock { lastSeen = max(lastSeen, at) }
    }

    func setMaxSessionAge(_ ms: Int?) { lock.withLock { maxSessionAgeMs = ms } }

    private func file(_ timestamp: Int) -> Window? {
        let window = lock.withLock { () -> Window? in
            guard let w = windows.last(where: { $0.startedAt <= timestamp }) else { return nil }
            lastSeen = max(lastSeen, timestamp)
            return w
        }
        if let window, let max = lock.withLock({ maxSessionAgeMs }), timestamp >= window.creationTime + max { return nil }
        if window == nil { unattributed(); writeBytes() }
        return window
    }
}

private let imageSessionLock = NSLock()
nonisolated(unsafe) private var busSession = ReplaySession(id: "", creationTime: 0)
nonisolated(unsafe) private var writingSession: ReplaySession?

func setBusSession(_ s: ReplaySession) { imageSessionLock.withLock { busSession = s } }
func currentBusSession() -> ReplaySession { imageSessionLock.withLock { busSession } }
@Sendable func imageSession() -> ReplaySession { imageSessionLock.withLock { writingSession ?? busSession } }
private func withImageSession(_ s: ReplaySession?, _ work: () -> Void) {
    imageSessionLock.withLock { writingSession = s }
    defer { imageSessionLock.withLock { writingSession = nil } }
    work()
}
