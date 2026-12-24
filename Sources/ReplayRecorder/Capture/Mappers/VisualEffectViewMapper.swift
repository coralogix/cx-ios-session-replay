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

struct VisualEffectViewMapper: WireframeMapper {
    let viewType: UIView.Type = UIVisualEffectView.self

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let effectView = view as? UIVisualEffectView else { return [] }
        if effectView.effect is UIVibrancyEffect { return [] }
        if isWindowSizedBackdrop(effectView) { return [] }
        if min(ctx.width, ctx.height) < 1 { return [] }
        if #available(iOS 16.0, *), effectView.effect == nil, view.replayHasAncestor(UICalendarView.self) {
            return []
        }
        if hostedByRNBlurView(effectView) {
            return [.shape(ShapeWireframe(
                id: ctx.id(for: WireframeIds.content),
                x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
                cornerRadius: BackgroundShape.cornerRadius(view, ctx),
                material: "blur"
            ))]
        }
        let radius = BackgroundShape.cornerRadius(view, ctx) ?? inheritedCornerRadius(effectView, ctx)
        let base: UIColor = radius != nil ? .systemBackground : .secondarySystemBackground
        return [.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: base
                .resolvedColor(with: view.traitCollection).withAlphaComponent(0.85).replayHexRGBA,
            cornerRadius: radius,
            material: radius != nil ? "elevated-blur" : "blur"
        ))]
    }

    private func hostedByRNBlurView(_ view: UIVisualEffectView) -> Bool {
        var cls: AnyClass? = view.superview.map { type(of: $0) }
        while let current = cls {
            if NSStringFromClass(current) == "BlurView" { return true }
            cls = class_getSuperclass(current)
        }
        return false
    }

    private func isWindowSizedBackdrop(_ view: UIVisualEffectView) -> Bool {
        guard let window = view.window else { return false }
        let frame = view.convert(view.bounds, to: window)
        return frame.width >= window.bounds.width * 0.95
            && frame.height >= window.bounds.height * 0.95
    }

    private static let platterRadius: Double = 13

    private func inheritedCornerRadius(_ view: UIVisualEffectView, _ ctx: MapperContext) -> Double? {
        var current: UIView = view
        for _ in 0..<3 {
            guard let parent = current.superview else { return nil }
            if parent.clipsToBounds, fills(view, parent) {
                let radius = Double(parent.layer.cornerRadius)
                guard radius > 0 else { return Self.platterRadius }
                let capsule = min(ctx.width, ctx.height) / 2
                return radius.isFinite ? min(radius, capsule) : capsule
            }
            current = parent
        }
        return nil
    }

    private func fills(_ view: UIView, _ container: UIView) -> Bool {
        let frame = view.convert(view.bounds, to: container)
        return abs(frame.minX - container.bounds.minX) <= 1
            && abs(frame.minY - container.bounds.minY) <= 1
            && abs(frame.width - container.bounds.width) <= 2
            && abs(frame.height - container.bounds.height) <= 2
    }
}
