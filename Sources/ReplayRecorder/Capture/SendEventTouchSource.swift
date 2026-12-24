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
import ObjectiveC

@MainActor
package final class SendEventTouchSource: TouchSource {

    private var tracker: TouchStrokeTracker?
    private weak var primaryTouch: UITouch?

    public init() {}

    private(set) var blockedRects: ReplayBlockedRects?

    public func start(_ onTouch: @escaping (TouchPhase, Double, Double) -> Void) { begin(nil, onTouch) }

    public func start(blockedRects: ReplayBlockedRects, _ onTouch: @escaping (TouchPhase, Double, Double) -> Void) {
        begin(blockedRects, onTouch)
    }

    private func begin(_ blockedRects: ReplayBlockedRects?, _ onTouch: @escaping (TouchPhase, Double, Double) -> Void) {
        self.blockedRects = blockedRects
        tracker = TouchStrokeTracker(
            dropStrokeAtDown: { [weak self] x, y in
                guard let self, let window = self.primaryTouch?.window else { return false }
                return self.dropsStrokeAtDown(in: window, screenX: x, screenY: y)
            },
            onTouch: onTouch)
        primaryTouch = nil
        SendEventSwizzle.install { [weak self] event in self?.handle(event) }
    }

    func dropsStrokeAtDown(in window: UIWindow, screenX: Double, screenY: Double) -> Bool {
        BlockedTouchArea.contains(in: window, screenX: screenX, screenY: screenY, rects: blockedRects)
    }

    public func stop() {
        SendEventSwizzle.uninstall()
        tracker = nil
        primaryTouch = nil
        blockedRects = nil
    }

    private func handle(_ event: UIEvent) {
        guard event.type == .touches, let tracker, let all = event.allTouches else { return }
        let touches = all.filter { touch in
            guard let window = touch.window else { return false }
            return WindowSource.capturesTouches(in: window)
        }
        guard !touches.isEmpty else { return }

        if let primary = primaryTouch,
           touches.contains(where: { $0 !== primary && $0.phase == .began }) {
            tracker.secondPointerDown()
            primaryTouch = nil
            return
        }

        if primaryTouch == nil {
            let active = touches.filter { $0.phase != .ended && $0.phase != .cancelled }
            if active.count == 1, let touch = active.first, touch.phase == .began {
                primaryTouch = touch
                let (x, y) = screenLocation(of: touch)
                tracker.down(x: x, y: y, timeMs: touch.timestamp * 1000)
            }
            return
        }

        guard let touch = primaryTouch else { return }
        let (x, y) = screenLocation(of: touch)
        let timeMs = touch.timestamp * 1000
        switch touch.phase {
        case .moved:
            tracker.move(x: x, y: y, timeMs: timeMs)
        case .ended:
            tracker.up(x: x, y: y, timeMs: timeMs)
            primaryTouch = nil
        case .cancelled:
            tracker.cancel(x: x, y: y, timeMs: timeMs)
            primaryTouch = nil
        case .began, .stationary:
            break
        @unknown default:
            break
        }
    }

    private func screenLocation(of touch: UITouch) -> (Double, Double) {
        let local = touch.location(in: nil)
        let origin = touch.window?.frame.origin ?? .zero
        return (Double(local.x + origin.x), Double(local.y + origin.y))
    }
}

@MainActor
enum SendEventSwizzle {

    fileprivate static var observer: ((UIEvent) -> Void)?
    static var rumObserver: ((UIEvent) -> Void)? { didSet { apply() } }
    private static var installed = false

    static func install(_ observer: @escaping (UIEvent) -> Void) {
        self.observer = observer
        apply()
    }

    static func uninstall() {
        observer = nil
        apply()
    }

    private static func apply() {
        let want = observer != nil || rumObserver != nil
        guard want != installed, let (original, replacement) = methods() else { return }
        method_exchangeImplementations(original, replacement)
        installed = want
    }

    fileprivate static func dispatch(_ event: UIEvent) {
        rumObserver?(event)
        observer?(event)
    }

    private static func methods() -> (Method, Method)? {
        guard
            let original = class_getInstanceMethod(
                UIApplication.self, #selector(UIApplication.sendEvent(_:))),
            let replacement = class_getInstanceMethod(
                UIApplication.self, #selector(UIApplication.cx_sr_sendEvent(_:)))
        else { return nil }
        return (original, replacement)
    }
}

extension UIApplication {
    @objc dynamic func cx_sr_sendEvent(_ event: UIEvent) {
        SendEventSwizzle.dispatch(event)
        cx_sr_sendEvent(event)
    }
}
