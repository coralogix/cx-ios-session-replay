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
import UIKit
import CryptoKit
@_spi(RumBus) import Coralogix
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

@MainActor
public enum SessionReplay {

    private static var adapter: RumReplayAdapter?
    @_spi(Engine) public static var onFlutterTokensForgotten: (([String]) -> Void)?
    private static var memoryObserver: NSObjectProtocol?
    private static var warn: (String) -> Void = { _ in }
    private static var clock: () -> Int = { 0 }
    private static var publish: @Sendable (ReplayToRum) -> Void = { _ in }
    private static var heardState = false
    private static var heard = HeardBox()
    @_spi(Plugin) public private(set) static var recorder: Recorder?
    private static var heldSlots: [String: SlotSnapshotSource] = [:]
    private static let heldRects = ReplayBlockedRects()
    private static var heldListeners: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private static var unsubscribe: (() -> Void)?
    private static var transport: ReplayTransport?
    private static var backgroundObserver: NSObjectProtocol?
    private static var generation = 0
    private static var busSubscription: RumBusSubscription?
    private static var bus: (id: String, kept: Bool, idle: Bool)?
    private static var foreground = true
    private static var target = UploadTargetBox()
    private static var warnedProxy = false
    private static var settingsSent = Set<String>()
    private static var apiPending = false
    private static var rolls: [String: Bool] = [:]
    private static var lastRecorded: String?
    private static var autoStart = true
    private static var busPaused = false
    private static var lifecycleObservers: [NSObjectProtocol] = []
    private static var sampleRate = 100
    private static var sampleRoll: (Int) -> Bool = Sampling.sampledIn

    /// Installs Session Replay. You can call it before or after Coralogix RUM is initialized. Unless
    /// `startRecordingImmediately` is `false`, recording begins as soon as RUM has an active session that it keeps.
    /// `sampleRate` is applied once to each session. Calling it again replaces the previous installation.
    public static func install(config: SessionReplayConfig = SessionReplayConfig()) {
        install(config: config, deps: InstallDeps())
    }

    /// Stops Session Replay and removes it, after sending what was already recorded. To change the configuration, call
    /// `uninstall()` and then `install(config:)`. Safe to call when not installed.
    public static func uninstall() {
        busSubscription?.cancel()
        busSubscription = nil
        adapter?.stopRecording()
        memoryObserver.map(NotificationCenter.default.removeObserver)
        memoryObserver = nil
        backgroundObserver.map(NotificationCenter.default.removeObserver)
        backgroundObserver = nil
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers = []
        if let recorder, let transport, let adapter {
            recorder.close()
            let unsubscribe = unsubscribe
            recorder.flush { adapter.writeBytes(); transport.flush(); transport.close(); unsubscribe?() }
        }
        unsubscribe = nil
        transport = nil
        setInstalledAdapter(nil)
        adapter = nil
        bus = nil
        setBusSession(ReplaySession(id: "", creationTime: 0))
        setImagePort(adapter: nil, recorder: nil)
        recorder = nil
        SlotGate.dropRotationWaits()
    }

    /// Starts recording. Does nothing if recording is already on or Session Replay is not installed.
    public static func startRecording() {
        guard let adapter else { return }
        let was = adapter.isRecording(), wasId = bus?.id ?? ""
        if !adapter.isGateOpen { apiPending = true }
        adapter.startRecording()
        announce(was: was, wasId: wasId)
    }

    /// Stops recording and sends what was recorded. Safe to call when not recording or not installed.
    public static func stopRecording() { stop(reason: "api") }

    private static func stop(reason: String) {
        guard let adapter else { return }
        let was = adapter.isRecording(), wasId = bus?.id ?? ""
        apiPending = false
        adapter.stopRecording()
        announce(was: was, wasId: wasId, stop: reason)
    }

    private static func announce(was: Bool, wasId: String, stop reason: String? = nil) {
        guard let adapter else { return }
        let now = adapter.isRecording(), id = bus?.id ?? ""
        if was, !now {
            if let reason { publish(.recordingStateChanged(sessionId: wasId, state: .stop, reason: reason)) }
            return
        }
        guard now, !was || id != wasId else { return }
        let start = apiPending ? "api" : autoStart ? "auto-start" : id != lastRecorded ? "new-session" : nil
        (apiPending, autoStart, lastRecorded) = (false, false, id)
        if let start { publish(.recordingStateChanged(sessionId: id, state: .start, reason: start)) }
    }

    private static var replaySettings: () -> [String: RumBusScalar] = { [:] }

    private static func flushBuffered() {
        guard let transport, let recorder, let adapter else { return }
        adapter.writeBytes(); transport.flush()
        recorder.flush { adapter.writeBytes(); transport.flush() }
    }

    private static func onBus(_ message: RumToReplay, _ installed: Int) {
        guard installed == generation, let adapter else { return }
        let was = adapter.isRecording(), wasId = bus?.id ?? ""
        switch message {
        case let .currentState(id, start, kept, idle, maskTag, publicKey, domain, proxyUrl, applicationName, maxAge):
            heardState = true
            adapter.setMaxSessionAge(maxAge)
            heard.set(true)
            takeMaskTag(maskTag)
            RumMaskTag.name = takenMaskTag()
            takeConfig(publicKey, domain, proxyUrl, applicationName)
            sessionIs(adapter, id, start, kept, idle)
        case let .sessionChanged(id, start, kept, idle):
            sessionIs(adapter, id, start, kept, idle)
        case let .configUpdate(publicKey, domain, proxyUrl, applicationName):
            takeConfig(publicKey, domain, proxyUrl, applicationName)
            return
        case .shuttingDown:
            bus = nil
            setBusSession(ReplaySession(id: "", creationTime: 0))
            autoStart = true
            settingsSent = []
        case .flushing:
            guard heardState, let recorder, let transport else { return }
            recorder.flush { transport.flush() }
            return
        }
        if let id = bus?.id, !id.isEmpty, settingsSent.insert(id).inserted {
            publish(.replaySettings(settings: replaySettings()))
        }
        adapter.setActive(rumActive && bus.flatMap { rolls[$0.id] } == true)
        let now = adapter.isRecording()
        if was && !now {
            let rotated = bus.map { $0.id != wasId } ?? false
            busPaused = !rotated
            adapter.engine.stop()
            if rotated { adapter.engine.dropInactiveMarker() }
        } else if now, !was, foreground {
            adapter.engine.start()
        } else if now, was, foreground, bus?.id != wasId {
            SlotGate.awaitKeyframes()
        }
        announce(was: was, wasId: wasId)
    }

    private static func sessionIs(_ adapter: RumReplayAdapter, _ id: String, _ start: Int, _ kept: Bool, _ idle: Bool) {
        adapter.open(id, creationTime: start)
        bus = (id, kept, idle)
        setBusSession(ReplaySession(id: id, creationTime: start))
        if !id.isEmpty, rolls[id] == nil { rolls[id] = kept && sampleRoll(sampleRate) }
    }

    private static func takeConfig(_ publicKey: String, _ domain: String, _ proxyUrl: String?, _ applicationName: String) {
        target.set(uploadTarget(publicKey: publicKey, domain: domain, proxyUrl: proxyUrl, applicationName: applicationName) {
            guard !warnedProxy else { return }
            warnedProxy = true
            warn("RUM's proxyUrl has no scheme or host, so Session Replay uploads directly to the Coralogix domain.")
        })
    }

    private static var rumActive: Bool { bus.map { $0.kept && !$0.idle } ?? false }

    /// Whether Session Replay is installed.
    public static func isInstalled() -> Bool {
        adapter != nil
    }

    /// Whether the session is being recorded now: Session Replay is installed, recording is on, and RUM's
    /// session is active and sampled for replay. In a session that is not sampled this is `false`, even after
    /// `startRecording()`.
    public static func isRecording() -> Bool {
        adapter?.isRecording() ?? false
    }

    /// Takes a screenshot of the app and returns its identifier. It works whether or not the session is being recorded or
    /// sampled.
    ///
    /// The screen is captured when you call it, and sent with the next upload. An image that is not ready within 3 seconds
    /// is shown as not available.
    ///
    /// - Returns: The screenshot identifier, or `nil` when Session Replay is not installed or RUM has no active session.
    public static func screenshot() -> String? {
        guard rumActive, let adapter, let bus else { return nil }
        let at = clock()
        let id = adapter.engine.snapshot()
        publish(.screenshotTaken(screenshotId: id, sessionId: bus.id, timestamp: at))
        return id
    }

    /// Sends an image that your own rendering code drew, and returns the identifier to use as the `resourceId` of an
    /// `image` wireframe. Returns `nil`, and stores nothing, when the session is not being recorded or `bytes` is empty or
    /// larger than 1.5 MB.
    public static func emitResource(mimeType: String, bytes: Data) -> String? {
        guard isRecording(), let recorder else { return nil }
        let id = recorder.emitResource(mimeType: mimeType, bytes: bytes)
        adapter?.writeBytes()
        return id
    }

    /// Registers a view that draws its own content, such as one from a cross-platform framework. No touches inside it
    /// are recorded until you call `pushBlockedRects`. You can call it before `install`.
    public static func registerBlockedRectView(_ view: UIView) {
        blockedRects.register(view)
    }

    /// Sets the areas of a registered view in which touches are not recorded, in points in the view's own coordinates.
    /// An empty array blocks nothing. Does nothing if the view is not registered.
    public static func pushBlockedRects(_ view: UIView, rects: [CGRect]) {
        blockedRects.push(view, rects: rects)
    }

    static var blockedRects: ReplayBlockedRects { recorder?.blockedRects ?? heldRects }

    static func dropPendingForTests() {
        heldSlots.removeAll()
        heldRects.clear()
        heldListeners.removeAll()
    }

    static func forgetMaskTagForTests() { maskTagLock.withLock { maskTag = nil }; RumMaskTag.name = nil; RumMaskTag.text = nil }

    static func forgetSessionsForTests() { (rolls, lastRecorded, autoStart, target) = ([:], nil, true, UploadTargetBox()) }

    static func install(config: SessionReplayConfig, deps: InstallDeps) {
        if adapter != nil { uninstall() }

        sampleRate = config.sampleRate
        sampleRoll = deps.sampleRoll
        bus = nil
        heardState = false
        setBusSession(ReplaySession(id: "", creationTime: 0))
        warn = deps.warn
        clock = deps.clock
        publish = deps.publish
        warnedProxy = false
        settingsSent = []
        apiPending = false
        busPaused = false
        RumMaskTag.mappers = config.recorder.customMappers
        RumMaskTag.text = config.recorder.privacy.text

        let replayEngine = deps.replayEngine()
        if replayEngine == nil, config.subFramework == "swiftui" {
            deps.warn("SessionReplayConfig.subFramework is \"swiftui\" but the SessionReplaySwiftUI engine was not found — "
                + "SwiftUI content will replay as plain boxes. Link the SessionReplaySwiftUI product "
                + "(static-archive setups also need -ObjC).")
        }

        let resolveWindows = deps.windowsProvider ?? { WindowSource.current() }
        let resolveScreen = deps.screenProvider ?? { WindowSource.screenBounds() }
        generation += 1
        let installed = generation
        let transport = deps.transport(target.get) {
            DispatchQueue.main.async { MainActor.assumeIsolated { if generation == installed, isRecording() { stop(reason: "recording-upload-failed") } } }
        }
        self.transport = transport
        let encoder = deps.encoder()
        nonisolated(unsafe) let log = deps.log
        transport.onHealth { report in
            let line = "replay-transport-health " + report.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            DispatchQueue.main.async { MainActor.assumeIsolated { log(line) } }
        }
        let started = StartedIds()
        let publish = deps.publish
        transport.onSent { session, recording in
            guard recording else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard !session.id.isEmpty, started.ids.insert(session.id).inserted else { return }
                publish(.recordingStarted(sessionId: session.id))
            } }
        }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak encoder] _ in MainActor.assumeIsolated { encoder?.trim() } }
        let c = config.recorder
        nonisolated(unsafe) let listed = transport
        let recorderConfig = RecorderConfig(
            privacy: c.privacy, customMappers: c.customMappers, backgroundReader: c.backgroundReader,
            checkableReader: c.checkableReader, maxResourceBytes: c.maxResourceBytes, isResourceKnown: { listed.uploaded($0) },
            maskTagName: { maskTagLock.withLock { maskTag } })
        let recorder = Recorder.create(
            windowsProvider: resolveWindows,
            screenProvider: resolveScreen,
            frameDriver: deps.frameDriver(),
            lifecycleObserver: NotificationLifecycleObserver(),
            keyboardObserver: NotificationKeyboardObserver(),
            touchSource: SendEventTouchSource(),
            engineMappers: replayEngine?.makeMappers(config: config.recorder) ?? [],
            config: recorderConfig,
            clock: deps.clock,
            encoder: encoder
        )
        self.recorder = recorder
        transport.forgetResource = { [weak recorder] id in
            let ids = recorder?.forgetResource(id) ?? []
            if !ids.isEmpty { onFlutterTokensForgotten?(ids) }
        }
        for (slotId, source) in heldSlots { recorder.registerSlotSnapshotSource(slotId: slotId, source: source) }
        heldRects.moveAll(to: recorder.blockedRects)
        for (key, listener) in heldListeners { recorder.addCaptureStartListener(key: key, listener) }
        heldSlots.removeAll()
        heldListeners.removeAll()
        let engine = recorder.engine
        let adapter = RumReplayAdapter(
            recorder: recorder, gateOpen: config.startRecordingImmediately,
            clock: deps.clock, framework: config.framework,
            subFramework: config.subFramework,
            hostSink: { transport.write($0) },
            slotSink: { transport.write($0) },
            resources: transport,
            unattributed: { transport.droppedUnattributed() },
            onStopped: { [weak engine] in
                guard generation == installed else { return }
                if busPaused { busPaused = false; engine?.flushInactiveMarker() }
                flushBuffered()
            }
        )
        replaySettings = { [sampleRate = config.sampleRate, privacy = c.privacy] in [
            "sampleRate": .number(Double(sampleRate)),
            "textPrivacy": .string(kebab(privacy.text)),
            "imagePrivacy": .string(kebab(privacy.image)),
            "touchPrivacy": .string(kebab(privacy.touch)),
            "maskTagResolved": .bool(!(maskTagLock.withLock { maskTag } ?? "").isEmpty),
            "sdkVersion": .string(replaySdkVersion),
        ] }
        unsubscribe = recorder.subscribeNumbered(captured: { adapter.reserve($0, $1) }) { event, capture in
            adapter.handle(event, capture: capture, arrival: currentBusSession())
        }
        self.adapter = adapter
        setInstalledAdapter(adapter)
        setImagePort(adapter: adapter, recorder: recorder)
        observeBackground(transport, recorder, begin: deps.beginBackgroundTask, end: deps.endBackgroundTask)
        observeForeground(engine)

        let heard = HeardBox()
        self.heard = heard
        nonisolated(unsafe) let (drainable, flushable) = (recorder, transport)
        busSubscription = CoralogixRum.subscribe { message in
            if case .flushing(fatal: true) = message, heard.get() {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
                    drainable.drainNow()
                    flushable.flush()
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onBus(message, installed) } }
        }
    }

    private static func observeForeground(_ engine: CaptureEngine) {
        foreground = UIApplication.shared.applicationState != .background
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { foreground = false }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak engine] _ in
                MainActor.assumeIsolated {
                    foreground = true
                    if isRecording() { engine?.start() }
                }
            },
        ]
    }

    private static func observeBackground(
        _ transport: ReplayTransport, _ recorder: Recorder, begin: @escaping @MainActor (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier,
        end: @escaping @MainActor (UIBackgroundTaskIdentifier) -> Void
    ) {
        nonisolated(unsafe) let (transport, begin, end) = (transport, begin, end)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                let task = BackgroundTask()
                let finish: @MainActor @Sendable () -> Void = {
                    guard !task.ended else { return }
                    task.ended = true
                    end(task.id)
                }
                task.id = begin(finish)
                transport.flush()
                recorder.flush {
                    transport.flush(then: { DispatchQueue.main.async { MainActor.assumeIsolated(finish) } })
                }
            }
        }
    }

    /// Sets the source that supplies the content of the area `slotId` when a screenshot is taken, or removes it with
    /// `nil`. Each area has its own source. A blank `slotId` is ignored. You can call it before `install`.
    public static func registerSlotSnapshotSource(slotId: String, source: SlotSnapshotSource?) {
        if let recorder { return recorder.registerSlotSnapshotSource(slotId: slotId, source: source) }
        guard !slotId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        heldSlots[slotId] = source
    }

    static func slotSnapshotSource(for slotId: String) -> SlotSnapshotSource? {
        recorder.map { $0.slotSnapshotSource(for: slotId) } ?? heldSlots[slotId]
    }

    /// Adds a record of content drawn outside UIKit to the recording, at the place of `view`. Used by cross-platform
    /// plugins.
    ///
    /// - Returns: `false` when nothing was sent: the session is not being recorded, `record` is not a JSON object, or
    ///   `view` is off screen. When `view` returns to the screen, `requestKeyframe` is called, and records are dropped
    ///   until you send a `full_snapshot`.
    @discardableResult
    public static func emitSlotRecord(
        from view: UIView, format: String, record: String, requestKeyframe: @escaping @MainActor () -> Void = {}
    ) -> Bool {
        guard let adapter, adapter.isRecording() else { return false }
        guard let parsed = try? JSONValue(parsing: record), case .object = parsed else { return false }
        let gate = SlotGate.of(view)
        gate.requestKeyframe = requestKeyframe
        let records = gate.admit(parsed, format: format)
        for r in records { adapter.engine.emitSlotRecord(slotId: SlotIds.of(view), format: format, record: r) }
        return !records.isEmpty
    }

    static func isCapturing() -> Bool { adapter.map { $0.isRecording() && $0.engine.isCapturing } ?? false }

    static func addCaptureStartListener(key: ObjectIdentifier, _ listener: @escaping @MainActor () -> Void) {
        if let recorder { return recorder.addCaptureStartListener(key: key, listener) }
        heldListeners[key] = listener
    }

    static var installedPrivacy: PrivacyConfig {
        adapter?.engine.installedPrivacy ?? PrivacyConfig()
    }
}

private final class HeardBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set(_ v: Bool) { lock.withLock { value = v } }
    func get() -> Bool { lock.withLock { value } }
}

private final class BackgroundTask: @unchecked Sendable {
    var id = UIBackgroundTaskIdentifier.invalid
    var ended = false
}

@MainActor private final class StartedIds { var ids: Set<String> = [] }

private let maskTagLock = NSLock()
nonisolated(unsafe) private var maskTag: String?
private func takeMaskTag(_ name: String) {
    maskTagLock.withLock { if maskTag == nil, !name.isEmpty { maskTag = name } }
}
private func takenMaskTag() -> String? { maskTagLock.withLock { maskTag } }

private let installedAdapterLock = NSLock()
nonisolated(unsafe) private var installedAdapterRef: RumReplayAdapter?
func setInstalledAdapter(_ a: RumReplayAdapter?) { installedAdapterLock.withLock { installedAdapterRef = a } }
func installedAdapter() -> RumReplayAdapter? { installedAdapterLock.withLock { installedAdapterRef } }

private func kebab(_ value: Any) -> String {
    "\(value)".reduce(into: "") { $0 += $1.isUppercase ? "-" + $1.lowercased() : String($1) }
}

func emitResourceMd5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

extension WebViewReplayBridge {
    @_spi(Plugin) public convenience init() {
        self.init(recorder: { SessionReplay.recorder }, register: SessionReplay.registerSlotSnapshotSource,
                  listen: SessionReplay.addCaptureStartListener, dispatch: WebViewReplayBridge.parseOnQueue)
    }
}
