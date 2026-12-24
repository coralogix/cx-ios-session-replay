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

struct Snapshot: Equatable {
    let width: Int
    let height: Int
    let wireframes: [Wireframe]
}

package enum SnapshotBuilder {

    @MainActor
    static func snapshot(
        window: UIView,
        registry: MapperRegistry = .default,
        masker: ContentMasker = NoOpMasker(),
        resources: ResourceSink = NoOpResourceSink()
    ) -> Snapshot {
        Snapshot(
            width: Int(window.bounds.width.rounded()),
            height: Int(window.bounds.height.rounded()),
            wireframes: ViewTraverser.wireframes(
                of: window, registry: registry, masker: masker, resources: resources)
        )
    }

    @MainActor
    static func snapshot(
        windows: [UIWindow],
        screen: CGRect,
        registry: MapperRegistry = .default,
        masker: ContentMasker = NoOpMasker(),
        resources: ResourceSink = NoOpResourceSink(),
        skippingClasses: Set<String> = WindowSource.keyboardWindowClassNames
    ) -> Snapshot {
        let painted = windows
            .filter { !$0.isHidden && !skippingClasses.contains(className(type(of: $0))) }
            .enumerated()
            .sorted { lhs, rhs in
                lhs.element.windowLevel.rawValue == rhs.element.windowLevel.rawValue
                    ? lhs.offset < rhs.offset
                    : lhs.element.windowLevel.rawValue < rhs.element.windowLevel.rawValue
            }
            .map(\.element)

        var wireframes: [Wireframe] = []
        for window in painted {
            let local = ViewTraverser.wireframes(
                of: window, registry: registry, masker: masker, resources: resources)
            let dx = Double(window.frame.origin.x), dy = Double(window.frame.origin.y)
            wireframes.append(contentsOf: local.map { $0.offsetBy(dx: dx, dy: dy) })
        }
        return Snapshot(
            width: Int(screen.width.rounded()),
            height: Int(screen.height.rounded()),
            wireframes: wireframes
        )
    }

    @MainActor
    public static func keyframe(window: UIView, timestamp: Int, resources: ResourceSink) -> FullSnapshotRecord {
        let snap = snapshot(window: window, resources: resources)
        return FullSnapshotRecord(timestamp: timestamp, width: snap.width, height: snap.height, wireframes: snap.wireframes)
    }

    @MainActor
    public static func keyframe(windows: [UIWindow], screen: CGRect, timestamp: Int, resources: ResourceSink) -> FullSnapshotRecord {
        let snap = snapshot(windows: windows, screen: screen, resources: resources)
        return FullSnapshotRecord(timestamp: timestamp, width: snap.width, height: snap.height, wireframes: snap.wireframes)
    }
}
