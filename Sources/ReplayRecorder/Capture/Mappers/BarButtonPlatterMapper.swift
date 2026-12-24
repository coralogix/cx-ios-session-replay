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

struct BarButtonPlatterMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self

    func matches(_ view: UIView) -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        var bar = view.superview
        while let current = bar, !(current is UINavigationBar || current is UIToolbar || current.replayIsFloatingBar) {
            bar = current.superview
        }
        guard bar != nil,
              BackgroundShape.fillHex(view) == nil,
              BackgroundShape.borderOf(view) == nil else { return false }
        if view.replayIsInsideNavigationBar, view.layer.cornerRadius > 0 {
            return view is UIButton || hostsButton(view)
        }
        if #available(iOS 27.0, *), bar is UINavigationBar,
           NSStringFromClass(type(of: view)).hasSuffix("PlatformGlassInteractionView") {
            return view.interactions.contains { NSStringFromClass(type(of: $0)).contains("PlatformGlass") } && hostsButton(view)
        }
        let inToolbar = view.replayIsInsideToolbar
        guard inToolbar || bar?.replayIsFloatingBar == true else { return false }
        if isSquarePlatterHost(view) { return !hasSquarePlatterHostAncestor(view) }
        return inToolbar && view is UIButton && !hasButtonAncestor(view) && !hasSquarePlatterHostAncestor(view)
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        return [.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: UIColor.systemBackground
                .resolvedColor(with: view.traitCollection).withAlphaComponent(0.65).replayHexRGBA,
            cornerRadius: min(ctx.width, ctx.height) / 2,
            material: "elevated-blur"
        ))]
    }

    private func hostsButton(_ view: UIView) -> Bool {
        view.subviews.contains {
            $0 is UIButton || NSStringFromClass(type(of: $0)).hasPrefix("_TtGC7SwiftUI16UIKitBarItemHost") || hostsButton($0)
        }
    }

    private func hasButtonAncestor(_ view: UIView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor {
            if current is UIButton { return true }
            ancestor = current.superview
        }
        return false
    }

    private func isSquarePlatterHost(_ view: UIView) -> Bool {
        view.bounds.width > 1
            && abs(view.bounds.width - view.bounds.height) < 0.5
            && !(view is UIButton)
            && BackgroundShape.fillHex(view) == nil
            && hostsButton(view)
    }

    private func hasSquarePlatterHostAncestor(_ view: UIView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor {
            if current is UIToolbar { return false }
            if isSquarePlatterHost(current) { return true }
            ancestor = current.superview
        }
        return false
    }
}

extension UIView {
    @MainActor
    var replayIsInsideNavigationBar: Bool { replayHasAncestor(UINavigationBar.self) }

    @MainActor
    var replayIsInsideToolbar: Bool { replayHasAncestor(UIToolbar.self) }

    @MainActor
    var replayBarChrome: UIView? {
        var ancestor = superview
        while let current = ancestor, !(current is UINavigationBar || current is UIToolbar) { ancestor = current.superview }
        let appViews: [UIView?]
        switch ancestor {
        case let bar as UINavigationBar:
            appViews = (bar.items ?? []).flatMap { item in
                [item.titleView] + ((item.leftBarButtonItems ?? []) + (item.rightBarButtonItems ?? [])).map(\.customView)
            }
        case let bar as UIToolbar: appViews = (bar.items ?? []).map(\.customView)
        default: appViews = []
        }
        return appViews.contains { $0.map(isDescendant(of:)) == true } ? nil : ancestor
    }

    @MainActor
    var replayIsInGlassBarButton: Bool { Self.glassBarButton.map { replayHasAncestor($0) } ?? false }
    private static let glassBarButton = NSClassFromString("_UIButtonBarButton") as? UIView.Type

    @MainActor
    var replayIsFloatingBar: Bool { Self.floatingBar.map { isKind(of: $0) } ?? false }
    private static let floatingBar = NSClassFromString("_UIFloatingBarContainerView") as? UIView.Type

    @MainActor
    func replayHasAncestor(_ type: UIView.Type) -> Bool {
        var ancestor = superview
        while let current = ancestor {
            if current.isKind(of: type) { return true }
            ancestor = current.superview
        }
        return false
    }
}
