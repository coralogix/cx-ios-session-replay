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

@_spi(Engine) public enum BackgroundShape {

    @MainActor
    public static func of(_ view: UIView, _ ctx: MapperContext, slot: String) -> ShapeWireframe? {
        let fill = fillHex(view)
        let border = borderOf(view)
        guard fill != nil || border != nil else { return nil }
        let corners = wireCorners(resolvedCorners(view, ctx))
        return ShapeWireframe(
            id: ctx.id(for: slot),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: fill,
            cornerRadius: corners.uniform,
            cornerRadii: corners.radii,
            border: border
        )
    }

    @MainActor
    static func list(_ view: UIView, _ ctx: MapperContext, slot: String) -> [ShapeWireframe] {
        guard let answer = ctx.backgroundReader?(view) else { return of(view, ctx, slot: slot).map { [$0] } ?? [] }
        let traits = view.traitCollection
        func hex(_ color: UIColor?) -> String? {
            guard let color = color?.resolvedColor(with: traits), color.cgColor.alpha > 0 else { return nil }
            return color.replayHexRGBA
        }
        func quad(_ values: [Double]?) -> [Double]? {
            guard let values, values.count == 4 else { return nil }
            return values.map { $0.isFinite ? max($0, 0) : 0 }
        }
        let fill = hex(answer.color)
        let widths = quad(answer.borderWidths) ?? [0, 0, 0, 0]
        let colors = answer.borderColors.flatMap { $0.count == 4 ? $0.map(hex) : nil } ?? [nil, nil, nil, nil]
        let paints = (0..<4).map { widths[$0] > 0 ? colors[$0] : nil }
        let uniform: Border? = paints[0].flatMap { first in
            paints.allSatisfy({ $0 == first }) && widths.allSatisfy({ $0 == widths[0] })
                ? Border(width: widths[0], color: first) : nil
        }

        var out: [ShapeWireframe] = []
        if fill != nil || uniform != nil {
            let radii = quad(answer.cornerRadii)
            let corners = wireCorners(radii?.contains(where: { $0 > 0 }) == true ? radii : resolvedCorners(view, ctx))
            out.append(ShapeWireframe(
                id: ctx.id(for: slot),
                x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
                backgroundColor: fill,
                cornerRadius: corners.uniform,
                cornerRadii: corners.radii,
                border: uniform
            ))
        }
        guard uniform == nil else { return out }
        let (x, y, w, h) = (ctx.x, ctx.y, ctx.width, ctx.height)
        let (t, r, b, l) = (widths[0], widths[1], widths[2], widths[3])
        let strips: [(String, CGRect)] = [
            (WireframeIds.borderTop, CGRect(x: x, y: y, width: w, height: t)),
            (WireframeIds.borderRight, CGRect(x: x + w - r, y: y, width: r, height: h)),
            (WireframeIds.borderBottom, CGRect(x: x, y: y + h - b, width: w, height: b)),
            (WireframeIds.borderLeft, CGRect(x: x, y: y, width: l, height: h)),
        ]
        for (side, (stripSlot, rect)) in strips.enumerated() {
            guard let color = paints[side] else { continue }
            out.append(ShapeWireframe(
                id: ctx.id(for: stripSlot),
                x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height),
                backgroundColor: color
            ))
        }
        return out
    }

    @MainActor
    static func fillHex(_ view: UIView) -> String? {
        guard let color = view.backgroundColor?.resolvedColor(with: view.traitCollection) else { return nil }
        guard color.cgColor.alpha > 0 else { return nil }
        if color.replayIsNearWhite, view.replayIsUnderVibrancy {
            return UIColor.separator.resolvedColor(with: view.traitCollection).replayHexRGBA
        }
        return color.replayHexRGBA
    }

    static func borderOf(_ view: UIView) -> Border? {
        let width = view.layer.borderWidth
        guard width > 0, let cgColor = view.layer.borderColor else { return nil }
        let color = UIColor(cgColor: cgColor)
        guard color.cgColor.alpha > 0 else { return nil }
        return Border(width: Double(width), color: color.replayHexRGBA)
    }

    @MainActor
    private static func resolvedCorners(_ view: UIView, _ ctx: MapperContext) -> [Double]? {
        ownCorners(view, ctx) ?? inheritedCorners(view, ctx)
    }

    @MainActor
    static func inheritedUniformRadius(_ view: UIView, _ ctx: MapperContext) -> Double? {
        wireCorners(inheritedCorners(view, ctx)).uniform
    }

    @MainActor
    private static func inheritedCorners(_ view: UIView, _ ctx: MapperContext) -> [Double]? {
        var ancestor = view.superview
        while let parent = ancestor {
            if !fills(view, parent) {
                let border = Double(parent.layer.borderWidth)
                guard border > 0, parent.clipsToBounds, fills(view, parent, inset: border),
                      let corners = ownCorners(parent, ctx) else { return nil }
                let outer = Double(parent.layer.cornerRadius)
                let capsule = min(ctx.width, ctx.height) / 2
                return corners.map { $0 > 0 && outer.isFinite && outer > 0 ? max(min(outer - border, capsule), 0) : max($0 - border, 0) }
            }
            if parent.clipsToBounds, let corners = ownCorners(parent, ctx) { return corners }
            ancestor = parent.superview
        }
        return nil
    }

    @MainActor
    private static func ownCorners(_ view: UIView, _ ctx: MapperContext) -> [Double]? {
        let capsule = min(ctx.width, ctx.height) / 2
        let raw = Double(view.layer.cornerRadius)
        if raw.isNaN, view.superview is UIPickerView { return [capsule, capsule, capsule, capsule] }
        if raw > 0 {
            let radius = raw.isFinite ? min(raw, capsule) : capsule
            let mask = view.layer.maskedCorners
            let corners = [
                mask.contains(.layerMinXMinYCorner) ? radius : 0,
                mask.contains(.layerMaxXMinYCorner) ? radius : 0,
                mask.contains(.layerMaxXMaxYCorner) ? radius : 0,
                mask.contains(.layerMinXMaxYCorner) ? radius : 0,
            ]
            return corners.contains(where: { $0 > 0 }) ? corners : nil
        }
        if #available(iOS 26.0, *) {
            let corners = [UIRectCorner.topLeft, .topRight, .bottomRight, .bottomLeft].map {
                let radius = Double(view.effectiveRadius(corner: $0))
                return radius.isFinite ? min(max(radius, 0), capsule) : capsule
            }
            return corners.contains(where: { $0 > 0 }) ? corners : nil
        }
        return nil
    }

    private static func wireCorners(_ quad: [Double]?) -> (uniform: Double?, radii: [Double]?) {
        guard let quad else { return (nil, nil) }
        if quad.dropFirst().allSatisfy({ $0 == quad[0] }) { return (quad[0], nil) }
        return (nil, quad)
    }

    @MainActor
    static func cornerRadius(_ view: UIView, _ ctx: MapperContext) -> Double? {
        let radius = Double(view.layer.cornerRadius)
        guard radius > 0 else { return inheritedCornerRadius(view, ctx) }
        let capsule = min(ctx.width, ctx.height) / 2
        return radius.isFinite ? min(radius, capsule) : capsule
    }

    @MainActor
    private static func inheritedCornerRadius(_ view: UIView, _ ctx: MapperContext) -> Double? {
        var ancestor = view.superview
        while let parent = ancestor {
            guard fills(view, parent) else { return nil }
            if parent.clipsToBounds {
                let radius = Double(parent.layer.cornerRadius)
                if radius > 0 {
                    let capsule = min(ctx.width, ctx.height) / 2
                    return radius.isFinite ? min(radius, capsule) : capsule
                }
            }
            ancestor = parent.superview
        }
        return nil
    }

    @MainActor
    private static func fills(_ view: UIView, _ container: UIView, inset: Double = 0) -> Bool {
        let frame = view.convert(view.bounds, to: container)
        let box = container.bounds.insetBy(dx: inset, dy: inset)
        return abs(frame.minX - box.minX) <= 1
            && abs(frame.minY - box.minY) <= 1
            && abs(frame.width - box.width) <= 2
            && abs(frame.height - box.height) <= 2
    }
}
