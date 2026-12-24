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

import UIKit
import CryptoKit

@_spi(Plugin) @MainActor
public final class Recorder {
    public let engine: CaptureEngine
    package let encoder: ImageEncoder
    public let blockedRects: ReplayBlockedRects
    package private(set) var isClosed = false
    package let maskTagName: @MainActor () -> String?

    private let stream: Stream
    private let pool: ImagePool
    private let maxResourceBytes: Int
    private var slotSources: [String: SlotSnapshotSource] = [:]
    private var listeners: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private var cancels: [() -> Void] = []

    private init(engine: CaptureEngine, encoder: ImageEncoder, blockedRects: ReplayBlockedRects, stream: Stream,
                 pool: ImagePool, maxResourceBytes: Int, maskTagName: @escaping @MainActor () -> String?) {
        self.maskTagName = maskTagName
        self.engine = engine
        self.encoder = encoder
        self.blockedRects = blockedRects
        self.stream = stream
        self.pool = pool
        self.maxResourceBytes = maxResourceBytes
    }

    public static func create(config: RecorderConfig = RecorderConfig()) -> Recorder {
        create(
            windowsProvider: { WindowSource.current() }, screenProvider: { WindowSource.screenBounds() },
            frameDriver: DisplayLinkFrameDriver(), lifecycleObserver: NotificationLifecycleObserver(),
            keyboardObserver: NotificationKeyboardObserver(), touchSource: SendEventTouchSource(),
            engineMappers: discoverReplayEngine()?.makeMappers(config: config) ?? [], config: config,
            clock: { Int(Date().timeIntervalSince1970 * 1000) }, encoder: .production())
    }

    package static func create(
        windowsProvider: @escaping @MainActor () -> [UIWindow],
        screenProvider: @escaping @MainActor () -> CGRect,
        frameDriver: FrameDriver = NoOpFrameDriver(),
        lifecycleObserver: LifecycleObserver = NoOpLifecycleObserver(),
        keyboardObserver: KeyboardObserver = NoOpKeyboardObserver(),
        touchSource: TouchSource = NoOpTouchSource(),
        engineMappers: [WireframeMapper] = [],
        config: RecorderConfig = RecorderConfig(),
        clock: @escaping () -> Int,
        encoder: ImageEncoder? = nil,
        deadlineMs: Int = 3000,
        postDelayed: @escaping @MainActor (Int, @escaping @MainActor () -> Void) -> Void = { ms, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { MainActor.assumeIsolated { work() } }
        }
    ) -> Recorder {
        let encoder = encoder ?? .inline()
        encoder.uploaded = config.isResourceKnown
        encoder.maxResourceBytes = config.maxResourceBytes
        let stream = Stream(isKnown: config.isResourceKnown)
        let blockedRects = ReplayBlockedRects()
        let owner = WeakRecorder()
        let engine = CaptureEngine(
            windowsProvider: windowsProvider, screenProvider: screenProvider, clock: clock,
            resources: EventSink { event in stream.deliver(event) },
            frameDriver: frameDriver, lifecycleObserver: lifecycleObserver, keyboardObserver: keyboardObserver,
            touchSource: touchSource, privacy: config.privacy, customMappers: config.customMappers,
            engineMappers: engineMappers,
            slotSourceResolver: { owner.recorder?.slotSnapshotSource(for: $0) },
            backgroundReader: config.backgroundReader, checkableReader: config.checkableReader,
            encoder: encoder, blockedRects: blockedRects, maskTagName: config.maskTagName)
        let pool = ImagePool(encoder: encoder, emit: stream.deliver, captured: stream.captured, deadlineMs: deadlineMs,
                             postDelayed: postDelayed)
        let recorder = Recorder(engine: engine, encoder: encoder, blockedRects: blockedRects, stream: stream, pool: pool,
                                maxResourceBytes: config.maxResourceBytes, maskTagName: config.maskTagName)
        owner.recorder = recorder
        recorder.cancels.append(engine.subscribe { event in
            if Thread.isMainThread { MainActor.assumeIsolated { pool.write(event) } } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { pool.write(event) } }
            }
        })
        recorder.cancels.append(engine.subscribe { [weak recorder] event in
            guard case .started = event else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { recorder?.listeners.values.forEach { $0() } } }
        })
        if let source = config.viewSource {
            recorder.cancels.append(engine.subscribe { [weak engine] event in
                switch event {
                case .started: MainActor.assumeIsolated { source.start { engine?.markView($0) } }
                case .stopped: MainActor.assumeIsolated { source.stop() }
                default: break
                }
            })
        }
        return recorder
    }

    public func subscribe(_ handler: @escaping (RecorderEvent) -> Void) -> () -> Void {
        subscribeNumbered(captured: { _, _ in }) { event, _ in handler(event) }
    }

    package func subscribeNumbered(
        captured: @escaping @MainActor (_ capture: Int, _ timestamp: Int) -> Void,
        _ handler: @escaping (RecorderEvent, _ capture: Int?) -> Void
    ) -> () -> Void {
        let id = stream.add(handler, captured: captured)
        let stream = self.stream
        return { stream.remove(id) }
    }

    nonisolated package func drainNow() { pool.drainNow() }

    @_spi(Plugin) public func holds(token: String) -> Bool { pool.holds(token) }

    package func flush(_ completion: @escaping () -> Void) { pool.flush(completion) }

    @discardableResult
    package func forgetResource(_ id: String) -> [String] {
        stream.forget(id)
        return pool.forget(id)
    }

    public func emitImage(token: String, rgba: Data, width: Int, height: Int, format: ImageEncoder.Format,
                          reply: @escaping (Bool) -> Void) {
        pool.emit(token: token, rgba: rgba, width: width, height: height, format: format, reply: reply)
    }

    public func emitResource(mimeType: String, bytes: Data) -> String? {
        guard !bytes.isEmpty, bytes.count <= maxResourceBytes else { return nil }
        let id = Insecure.MD5.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        stream.send(.resource(id: id, mimeType: mimeType, bytes: bytes))
        return id
    }

    public func registerSlotSnapshotSource(slotId: String, source: SlotSnapshotSource?) {
        guard !isClosed, !slotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        slotSources[slotId] = source
    }

    package func slotSnapshotSource(for slotId: String) -> SlotSnapshotSource? { slotSources[slotId] }

    public func addCaptureStartListener(key: ObjectIdentifier, _ listener: @escaping @MainActor () -> Void) {
        guard !isClosed else { return }
        listeners[key] = listener
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        engine.stop()
        cancels.forEach { $0() }
        cancels = []
        slotSources.removeAll()
        listeners.removeAll()
        blockedRects.clear()
        pool.close()
    }
}

@MainActor private final class WeakRecorder { weak var recorder: Recorder? }

private final class Stream: @unchecked Sendable {
    private typealias Subscriber = (id: Int, handler: (RecorderEvent, Int?) -> Void, captured: @MainActor (Int, Int) -> Void)
    private let lock = NSLock()
    private var subscribers: [Subscriber] = []
    private var next = 0
    private var sent = Set<String>()
    private let isKnown: @Sendable (String) -> Bool

    init(isKnown: @escaping @Sendable (String) -> Bool) { self.isKnown = isKnown }

    func add(_ handler: @escaping (RecorderEvent, Int?) -> Void, captured: @escaping @MainActor (Int, Int) -> Void) -> Int {
        lock.withLock {
            next += 1
            subscribers.append((next, handler, captured))
            return next
        }
    }

    func remove(_ id: Int) { lock.withLock { subscribers.removeAll { $0.id == id } } }

    func forget(_ id: String) { _ = lock.withLock { sent.remove(id) } }

    func deliver(_ event: RecorderEvent) { deliver(event, nil) }

    func deliver(_ event: RecorderEvent, _ capture: Int?) {
        if case .resource(let id, _, _) = event, lock.withLock({ isKnown(id) || !sent.insert(id).inserted }) { return }
        send(event, capture)
    }

    func send(_ event: RecorderEvent, _ capture: Int? = nil) { lock.withLock { subscribers }.forEach { $0.handler(event, capture) } }

    @MainActor func captured(_ capture: Int, _ timestamp: Int) { lock.withLock { subscribers }.forEach { $0.captured(capture, timestamp) } }
}
