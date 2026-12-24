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

import SwiftUI
import UIKit
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

struct HostingViewMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self
    var walks = true

    private static let hostPrefix = "_TtGC7SwiftUI14_UIHostingView"
    private static var verdicts: [ObjectIdentifier: Bool] = [:]

    func matches(_ view: UIView) -> Bool {
        let cls: AnyClass = type(of: view)
        if let hit = Self.verdicts[ObjectIdentifier(cls)] { return hit }
        var current: AnyClass? = cls
        var hit = false
        while let c = current, !hit {
            hit = NSStringFromClass(c).hasPrefix(Self.hostPrefix)
            current = class_getSuperclass(c)
        }
        Self.verdicts[ObjectIdentifier(cls)] = hit
        return hit
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] { [] }

    func mapNodes(_ view: UIView, _ ctx: MapperContext) -> [MappedNode] {
        var out = BackgroundShape.of(view, ctx, slot: "background").map { [MappedNode.wireframe(.shape($0))] } ?? []
        if walks, #available(iOS 15, *), let list = DisplayList.lastList(view) {
            var walk = DisplayListWalk(host: view, ctx: ctx)
            walk.walk(list)
            if !walk.blockedTouch.isEmpty { ctx.blockedRects.register(view) }
            ctx.blockedRects.push(view, rects: walk.blockedTouch)
            return out + walk.out + Self.rendererViews(view)
        }
        if walks, #available(iOS 15, *), DisplayList.awaitsFirstRender(view) { return out + Self.unwalkable(view) }
        out.append(.wireframe(.placeholder(PlaceholderWireframe(
            id: ctx.id(for: "sw:host"), x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height, label: "SwiftUI"))))
        return out + Self.unwalkable(view)
    }

    @available(iOS 15, *)
    static func rendererViews(_ host: UIView) -> [MappedNode] {
        host.subviews.flatMap { sub -> [MappedNode] in
            let name = NSStringFromClass(type(of: sub))
            if renderers.contains(where: name.hasSuffix) { return [.subview(sub, .consumed)] }
            if name.contains("PlatformViewHost") || DisplayList.lastList(sub) != nil { return [] }
            return rendererViews(sub)
        }
    }
    private static let renderers = ["SwiftUI._UIGraphicsView", "SwiftUI.CGDrawingView", "_UIShapeHitTestingView"]

    static func unwalkable(_ host: UIView) -> [MappedNode] {
        func markers(_ v: UIView) -> [ReplayMarkerView] {
            ((v as? ReplayMarkerView).map { [$0] } ?? []) + v.subviews.flatMap(markers)
        }
        let marks = markers(host).map { (mark: $0, rect: $0.convert($0.bounds, to: host)) }
        return host.subviews.map { sub in
            let frame = sub.convert(sub.bounds, to: host)
            let hit = marks.filter { !$0.rect.intersection(frame).isEmpty }.map(\.mark)
            if markers(sub).contains(where: \.replayBlocked) { return .subview(sub, SubviewState(blocked: true)) }
            if hit.contains(where: \.replayBlocked) { return .subview(sub, .consumed) }
            let kind = hit.compactMap { $0.replayInputMark?.kind }.reduce(nil) { TextKind.stricter($0, $1) }
            return .subview(sub, SubviewState(textOverride: .maskAll, imageOverride: .maskAll, kindFloor: kind))
        }
    }
}
