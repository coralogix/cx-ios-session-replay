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

enum WireframeIds {

    static let content = "content"
    static let indicator = "indicator"

    static let background = "background"

    static let track = "track"

    static let thumb = "thumb"

    static let borderTop = "border-top"
    static let borderRight = "border-right"
    static let borderBottom = "border-bottom"
    static let borderLeft = "border-left"

    private final class SlotBox { var slots: [String: Int] = [:] }

    private nonisolated(unsafe) static let key = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    @MainActor private static var counter = 0

    @MainActor static func resolveId(_ view: UIView, slot: String) -> Int {
        let box: SlotBox
        if let existing = objc_getAssociatedObject(view, key) as? SlotBox {
            box = existing
        } else {
            box = SlotBox()
            objc_setAssociatedObject(view, key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if let id = box.slots[slot] { return id }
        counter += 1
        box.slots[slot] = counter
        return counter
    }
}
