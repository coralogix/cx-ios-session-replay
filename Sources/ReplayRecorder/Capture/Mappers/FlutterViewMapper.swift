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

struct FlutterViewMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self
    var stopsTraversal: Bool { true }

    private static var verdicts: [ObjectIdentifier: Bool] = [:]

    func matches(_ view: UIView) -> Bool {
        let key = ObjectIdentifier(type(of: view))
        if let hit = Self.verdicts[key] { return hit }
        var found = false
        var cls: AnyClass? = type(of: view)
        while let c = cls, !found {
            found = className(c) == "FlutterView"
            cls = class_getSuperclass(c)
        }
        Self.verdicts[key] = found
        return found
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        [.foreignSlot(ForeignSlotWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            slotId: SlotIds.of(view),
            sourceType: "flutter"
        ))]
    }
}
