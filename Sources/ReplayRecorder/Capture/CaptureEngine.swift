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

@MainActor
package protocol FrameDriver {
    func start(_ onFrame: @escaping () -> Void)
    func stop()
}

package struct NoOpFrameDriver: FrameDriver {
    nonisolated public init() {}
    public func start(_ onFrame: @escaping () -> Void) {}
    public func stop() {}
}

@MainActor
package protocol LifecycleObserver {
    func start(onBackground: @escaping () -> Void, onForeground: @escaping () -> Void)
    func stop()
}

package struct NoOpLifecycleObserver: LifecycleObserver {
    nonisolated public init() {}
    public func start(onBackground: @escaping () -> Void, onForeground: @escaping () -> Void) {}
    public func stop() {}
}

@MainActor
package protocol KeyboardObserver {
    func start(onKeyboard: @escaping (_ visible: Bool, _ height: Int) -> Void)
    func stop()
}

package struct NoOpKeyboardObserver: KeyboardObserver {
    nonisolated public init() {}
    public func start(onKeyboard: @escaping (_ visible: Bool, _ height: Int) -> Void) {}
    public func stop() {}
}

@MainActor
package protocol TouchSource {
    func start(_ onTouch: @escaping (TouchPhase, Double, Double) -> Void)
    func start(blockedRects: ReplayBlockedRects, _ onTouch: @escaping (TouchPhase, Double, Double) -> Void)
    func stop()
}

extension TouchSource {
    package func start(blockedRects: ReplayBlockedRects, _ onTouch: @escaping (TouchPhase, Double, Double) -> Void) {
        start(onTouch)
    }
}

package struct NoOpTouchSource: TouchSource {
    nonisolated public init() {}
    public func start(_ onTouch: @escaping (TouchPhase, Double, Double) -> Void) {}
    public func stop() {}
}

@_spi(Plugin) public final class CaptureEngine: @unchecked Sendable {

    private let lock = NSLock()
    private var subscribers: [(id: Int, handler: (RecorderEvent) -> Void)] = []
    private var nextSubscriber = 0
    private var lastEmitted = Int.min
    private var sessionOpen = false

    private let windowsProvider: @MainActor () -> [UIWindow]
    private let screenProvider: @MainActor () -> CGRect
    private let clock: () -> Int
    private let resources: ResourceSink
    private let privacy: PrivacyConfig
    private let masker: ContentMasker
    private let keyframeIntervalMillis: Int
    private let windowMillis: Int
    private let frameDriver: FrameDriver
    private let lifecycleObserver: LifecycleObserver
    private let keyboardObserver: KeyboardObserver
    private let touchSource: TouchSource
    private let customMappers: [ReplayViewMapper]
    private let backgroundReader: (@MainActor (UIView) -> ReplayBackground?)?
    private let checkableReader: (@MainActor (UIView) -> Bool)?
    private let maskTagName: @MainActor () -> String?
    private let engineMappers: [WireframeMapper]
    private let screenshotSkewMillis: Int
    private let slotSourceResolver: @MainActor (String) -> SlotSnapshotSource?
    private let encoder: ImageEncoder?
    private let postDelayed: @MainActor (Int, @escaping @MainActor () -> Void) -> Void
    private let blockedRects: ReplayBlockedRects

    package var installedPrivacy: PrivacyConfig { privacy }

    @MainActor private var processor: SnapshotProcessor?
    @MainActor private var scheduler: CaptureScheduler?
    @MainActor private var capturing = false
    @MainActor private var lastViewName: String?
    @MainActor private var pendingInactiveAt: (raw: Int, stamp: Int)?
    @MainActor private var backgrounded = false

    @_spi(Plugin) @MainActor public var isCapturing: Bool { capturing && !backgrounded }
    @MainActor private var offSince: Int?
    @MainActor private var lastOffWindow: Range<Int>?
    @MainActor package func wasOff(atWallMillis ms: Int) -> Bool { lastOffWindow?.contains(ms) ?? false }
    @MainActor private func closeOffWindow() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        if let since = offSince, since < now { lastOffWindow = since..<now }
        offSince = nil
    }
    @MainActor private var lastKeyboard: (visible: Bool, height: Int)?
    @MainActor private lazy var registry = MapperRegistry(
        mappers: customMappers.map(CustomMapperAdapter.init) + engineMappers + MapperRegistry.defaultMappers(),
        backgroundReader: backgroundReader,
        checkableReader: checkableReader,
        maskTagName: maskTagName,
        encoder: encoder ?? .inline(),
        blockedRects: blockedRects)

    package init(
        windowsProvider: @escaping @MainActor () -> [UIWindow],
        screenProvider: @escaping @MainActor () -> CGRect,
        clock: @escaping () -> Int,
        resources: ResourceSink = NoOpResourceSink(),
        keyframeIntervalMillis: Int = 3000,
        windowMillis: Int = 64,
        frameDriver: FrameDriver = NoOpFrameDriver(),
        lifecycleObserver: LifecycleObserver = NoOpLifecycleObserver(),
        keyboardObserver: KeyboardObserver = NoOpKeyboardObserver(),
        touchSource: TouchSource = NoOpTouchSource(),
        privacy: PrivacyConfig = PrivacyConfig(),
        customMappers: [ReplayViewMapper] = [],
        engineMappers: [WireframeMapper] = [],
        slotSourceResolver: @escaping @MainActor (String) -> SlotSnapshotSource? = { _ in nil },
        screenshotSkewMillis: Int = 500,
        backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? = nil,
        checkableReader: (@MainActor (UIView) -> Bool)? = nil,
        encoder: ImageEncoder? = nil,
        blockedRects: ReplayBlockedRects = ReplayBlockedRects(),
        maskTagName: @escaping @MainActor () -> String? = { nil },
        postDelayed: @escaping @MainActor (Int, @escaping @MainActor () -> Void) -> Void = { ms, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { MainActor.assumeIsolated { work() } }
        }
    ) {
        self.windowsProvider = windowsProvider
        self.screenProvider = screenProvider
        self.clock = clock
        self.privacy = privacy
        self.masker = PrivacyMasker(privacy: privacy)
        self.resources = resources
        self.keyframeIntervalMillis = keyframeIntervalMillis
        self.windowMillis = windowMillis
        self.frameDriver = frameDriver
        self.lifecycleObserver = lifecycleObserver
        self.keyboardObserver = keyboardObserver
        self.touchSource = touchSource
        self.customMappers = customMappers
        self.backgroundReader = backgroundReader
        self.checkableReader = checkableReader
        self.maskTagName = maskTagName
        self.engineMappers = engineMappers
        self.screenshotSkewMillis = screenshotSkewMillis
        self.slotSourceResolver = slotSourceResolver
        self.encoder = encoder
        self.postDelayed = postDelayed
        self.blockedRects = blockedRects
    }

    package func subscribe(_ handler: @escaping (RecorderEvent) -> Void) -> () -> Void {
        let id = lock.withLock { () -> Int in
            nextSubscriber += 1
            subscribers.append((nextSubscriber, handler))
            return nextSubscriber
        }
        return { [weak self] in self?.lock.withLock { self?.subscribers.removeAll { $0.id == id } } }
    }

    public func start() { runOnMain { self.beginCapturing() } }

    public func stop() {
        runOnMain {
            self.endCapturing()
            self.publish(.stopped)
        }
    }

    @MainActor
    public func requestKeyframe() {
        lastViewName = nil
        processor?.requestKeyframe()
    }

    @MainActor
    package func keyframeNow() {
        processor?.requestKeyframe()
    }

    private func publish(_ event: RecorderEvent) {
        for s in lock.withLock({ subscribers }) { s.handler(event) }
    }

    private func stamp(_ at: Int) -> Int {
        lock.withLock {
            lastEmitted = max(at, lastEmitted + 1)
            return lastEmitted
        }
    }

    @MainActor
    package func snapshot() -> String {
        let id = "ios-shot-" + UUID().uuidString.prefix(8).lowercased()
        let windows = windowsProvider()
        guard !windows.isEmpty else { return id }
        let instant = stamp(clock())
        let registry = self.registry
        let snapshot = registry.encoder.screenshotWalk {
            ReplaySignposts.interval("cxsr-capture") {
                SnapshotBuilder.snapshot(
                    windows: windows, screen: screenProvider(), registry: registry, masker: masker, resources: resources)
            }
        }
        guard snapshot.width >= 1, snapshot.height >= 1 else { return id }

        let pullSlots = {
            let seen = VisitedSlots()
            for case .foreignSlot(let slot) in snapshot.wireframes {
                self.pullSlot(slot.slotId, seen: seen, handle: id, instant: instant)
            }
        }
        publish(.snapshot(handle: id, records: [.fullSnapshot(FullSnapshotRecord(
            timestamp: instant, width: snapshot.width, height: snapshot.height, wireframes: snapshot.wireframes))]))
        pullSlots()
        return id
    }

    @MainActor
    package func shutdownEncoder() { registry.encoder.shutdownNow() }

    private final class VisitedSlots { var ids = Set<String>() }

    @MainActor
    private func pullSlot(
        _ slotId: String, seen: VisitedSlots, handle: String, instant: Int
    ) {
        guard seen.ids.insert(slotId).inserted else { return }
        guard let source = slotSourceResolver(slotId) else { return }
        source.snapshot(slotId: slotId) { [weak self] result in
            guard let self, self.shipScreenshotSlot(
                result, slotId: slotId, handle: handle, instant: instant),
                let result else { return }
            for nested in result.nestedSlotIds {
                self.pullSlot(nested, seen: seen, handle: handle, instant: instant)
            }
        }
    }

    @_spi(Plugin) @discardableResult
    public func emitSlotRecord(slotId: String, format: String, record: JSONValue) -> Bool {
        guard lock.withLock({ sessionOpen }) else { return false }
        publish(.slotRecord(slotId: slotId, format: format, record: record, timestamp: stamp(clock())))
        return true
    }

    @MainActor
    private func shipScreenshotSlot(
        _ result: SlotSnapshot?, slotId: String, handle: String, instant: Int
    ) -> Bool {
        guard let result else { return false }
        guard abs(result.readTimeMillis - instant) <= screenshotSkewMillis else { return false }
        publish(.snapshotSlot(handle: handle, slotId: slotId, format: result.format, records: result.records))
        return true
    }

    @MainActor
    package func tick() {
        guard capturing, !backgrounded else { return }
        scheduler?.onTick()
    }

    @MainActor
    private func beginCapturing() {
        guard !capturing else { return }
        capturing = true
        encoder?.onKept = { [weak self] in self?.keyframeNow() }
        if let stopped = pendingInactiveAt {
            pendingInactiveAt = nil
            if clock() > stopped.raw { emitStamped(.lifecycle(LifecycleRecord(timestamp: stopped.stamp, phase: "inactive"))) }
        }
        backgrounded = false
        processor = SnapshotProcessor(keyframeIntervalMillis: keyframeIntervalMillis)
        scheduler = CaptureScheduler(windowMillis: windowMillis, clock: clock, onCapture: { [weak self] in
            self?.captureFrame()
        })
        frameDriver.start { [weak self] in self?.tick() }
        lifecycleObserver.start(
            onBackground: { [weak self] in self?.appDidEnterBackground() },
            onForeground: { [weak self] in self?.appWillEnterForeground() })
        keyboardObserver.start(
            onKeyboard: { [weak self] visible, height in self?.onKeyboardChanged(visible: visible, height: height) })
        touchSource.start(blockedRects: blockedRects) { phase, x, y in self.onTouch(phase, x, y) }
        closeOffWindow()
        lock.withLock { sessionOpen = true }
        publish(.started)
    }

    @MainActor
    private func endCapturing() {
        guard capturing else { return }
        capturing = false
        lock.withLock { sessionOpen = false }
        pendingInactiveAt = pendingInactiveAt ?? inactiveInstant()
        if !backgrounded { offSince = Int(Date().timeIntervalSince1970 * 1000) }
        frameDriver.stop()
        lifecycleObserver.stop()
        keyboardObserver.stop()
        touchSource.stop()
        lastKeyboard = nil
        processor = nil
        scheduler = nil
    }

    @MainActor
    private func captureFrame() {
        ReplaySignposts.interval("cxsr-capture") {
            SlotGate.refreshAll()
            registry.encoder.nextCapture()
            let windows = windowsProvider()
            guard !windows.isEmpty else { return }
            let snapshot = SnapshotBuilder.snapshot(
                windows: windows, screen: screenProvider(), registry: registry, masker: masker, resources: resources)
            guard let record = processor?.process(snapshot, now: clock()) else { return }
            emit(record)
        }
    }

    @MainActor
    package func markView(_ screenName: String) {
        guard capturing else { return }
        guard screenName != lastViewName else { return }
        lastViewName = screenName
        processor?.requestKeyframe()
        emit(.view(ViewMarkerRecord(timestamp: clock(), name: screenName)))
    }

    @MainActor
    package func flushInactiveMarker() {
        guard !capturing, let stopped = pendingInactiveAt else { return }
        pendingInactiveAt = nil
        emitStamped(.lifecycle(LifecycleRecord(timestamp: stopped.stamp, phase: "inactive")))
    }

    @MainActor
    package func dropInactiveMarker() {
        guard !capturing else { return }
        pendingInactiveAt = nil
    }

    @MainActor
    package func appDidEnterBackground() {
        guard capturing else { return }
        pendingInactiveAt = inactiveInstant()
        if !backgrounded { offSince = Int(Date().timeIntervalSince1970 * 1000) }
        backgrounded = true
    }

    @MainActor
    package func appWillEnterForeground() {
        guard capturing else { return }
        let restarted = backgrounded
        backgrounded = false
        if restarted { closeOffWindow(); publish(.started) }
        guard let stopped = pendingInactiveAt else { return }
        pendingInactiveAt = nil
        emitStamped(.lifecycle(LifecycleRecord(timestamp: stopped.stamp, phase: "inactive")))
        processor?.requestKeyframe()
    }

    @MainActor
    package func onKeyboardChanged(visible: Bool, height: Int) {
        guard capturing, !backgrounded else { return }
        if let last = lastKeyboard, last.visible == visible, last.height == height { return }
        lastKeyboard = (visible: visible, height: height)
        emit(.keyboard(KeyboardRecord(timestamp: clock(), visible: visible, height: height)))
    }

    @MainActor
    package func onTouch(_ phase: TouchPhase, _ x: Double, _ y: Double) {
        guard capturing, !backgrounded else { return }
        guard privacy.touch != .hide else { return }
        if processor?.owesKeyframe == true { captureFrame() }
        emit(.touch(TouchRecord(timestamp: clock(), phase: phase, x: x, y: y)))
    }

    @MainActor
    private func emit(_ record: Record) {
        publish(.record(record.at(stamp(record.timestamp))))
    }

    @MainActor
    private func inactiveInstant() -> (raw: Int, stamp: Int) {
        let raw = clock()
        return (raw, stamp(raw))
    }

    @MainActor
    private func emitStamped(_ record: Record) {
        lock.withLock { lastEmitted = max(lastEmitted, record.timestamp) }
        publish(.record(record))
    }

    private func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }
}
