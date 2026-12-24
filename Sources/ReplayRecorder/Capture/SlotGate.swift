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

@_spi(Plugin) @MainActor
public final class SlotGate {
    private weak var view: UIView?
    public var requestKeyframe: @MainActor () -> Void = {}
    package var watchesBlocked = false
    package var droppedWhileBlocked = false
    private var onScreen: Bool?
    private var awaitingKeyframe = false
    private var rotationWait = false
    private var heldMarker: Any?

    private init(_ view: UIView) { self.view = view }

    private nonisolated(unsafe) static let key =
        UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))
    private static let all = NSHashTable<SlotGate>.weakObjects()

    public static func of(_ view: UIView) -> SlotGate {
        if let gate = objc_getAssociatedObject(view, key) as? SlotGate { return gate }
        let gate = SlotGate(view)
        objc_setAssociatedObject(view, key, gate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        all.add(gate)
        return gate
    }

    static func refreshAll() { all.allObjects.forEach { $0.refresh() } }

    package static func awaitKeyframes() {
        for gate in all.allObjects where gate.onScreen == true {
            gate.awaitingKeyframe = true
            gate.rotationWait = true
            gate.heldMarker = nil
            gate.requestKeyframe()
        }
    }

    package static func dropRotationWaits() {
        for gate in all.allObjects where gate.rotationWait {
            gate.rotationWait = false
            gate.awaitingKeyframe = false
            gate.heldMarker = nil
        }
    }

    func refresh() {
        let now = view.map { ViewTraverser.isOnScreen($0) && !(watchesBlocked && Self.blocked($0)) } ?? false
        if now, onScreen == false || droppedWhileBlocked {
            droppedWhileBlocked = false
            awaitingKeyframe = true
            rotationWait = false
            heldMarker = nil
            requestKeyframe()
        }
        onScreen = now
    }

    public func admit(_ record: JSONValue, format: String) -> [JSONValue] {
        guard case .object(let o) = record else { return admit(record, type: nil, format: format) }
        return admit(record, type: o["type"], format: format)
    }

    private static func blocked(_ view: UIView) -> Bool { sequence(first: view, next: \.superview).contains(where: \.replayBlocked) }

    package func admit<Payload>(_ payload: Payload, type: JSONValue?, format: String) -> [Payload] {
        refresh()
        guard onScreen == true else { return [] }
        guard awaitingKeyframe else { return [payload] }
        if type == (format == "rrweb" ? .int(4) : .string("view")) { heldMarker = payload; return [] }
        guard type == (format == "rrweb" ? .int(2) : .string("full_snapshot")) else { return [] }
        awaitingKeyframe = false
        rotationWait = false
        defer { heldMarker = nil }
        return [heldMarker as? Payload, payload].compactMap { $0 }
    }
}
