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

struct RoundedClip {
    let rect: CGRect
    let radii: [Double]
}

@available(iOS 15, *)
extension DisplayListWalk {

    func shape(_ path: Path, _ paint: Any?, _ fit: ShapeGeometry.Fit?, eoFill: Bool, local: CGAffineTransform,
               slot: String, _ ctx: MapperContext) -> Wireframe? {
        let box = toRoot(path.boundingRect.applying(local))
        let k = Self.scale(local)
        let color = Self.paintColor(paint).map { ColorMatrix.apply(mapping.filters, to: $0) }
        if let hex = color?.replayHex {
            switch fit {
            case .box(let radii)?:
                return shapeWireframe(box, radii.map { $0 * k }, fill: hex, slot: slot, ctx)
            case .ring(let width, let radii)?:
                return shapeWireframe(box, radii.map { $0 * k }, border: Border(width: width * k, color: hex),
                                      slot: slot, ctx)
            case nil:
                break
            }
        }
        guard let color, let raster = PathRaster.wireframe(path, color: color, eoFill: eoFill, local: local, slot: slot,
                                                           recent: "\(ObjectIdentifier(host))|\(slot)", ctx)
        else { return placeholder("shape", box, slot, ctx) }
        return raster.first
    }

    func material(_ box: CGRect, radii: [Double] = [0, 0, 0, 0], elevated: Bool, slot: String,
                  _ ctx: MapperContext) -> Wireframe {
        let base = UIColor.systemBackground.resolvedColor(with: host.traitCollection).withAlphaComponent(0.85)
        return shapeWireframe(box, radii, fill: base.replayHexRGBA, material: elevated ? "elevated-blur" : "blur",
                              slot: slot, ctx)
    }

    func glass(_ path: Path, local: CGAffineTransform, slot: String, _ ctx: MapperContext) -> [Wireframe] {
        let radii = (ShapeGeometry.cornerRadii(path, eoFill: false) ?? [0, 0, 0, 0]).map { $0 * Self.scale(local) }
        return [material(toRoot(path.boundingRect.applying(local)), radii: radii, elevated: true, slot: slot, ctx)]
    }

    func roundedClip(_ path: Path, _ radii: [Double]?, _ local: CGAffineTransform) -> RoundedClip? {
        guard let radii, radii.contains(where: { $0 > 0.5 }) else { return nil }
        let k = Self.scale(local)
        return RoundedClip(rect: toRoot(path.boundingRect.applying(local)), radii: radii.map { $0 * k })
    }

    func adjusted(_ wireframe: Wireframe, _ s: State) -> Wireframe {
        switch wireframe {
        case .shape(let w):
            guard let clip = s.roundedClip else { return wireframe }
            var box = Self.box(wireframe)
            if w.border == nil, w.cornerRadius == nil, w.cornerRadii == nil { box = box.intersection(clip.rect) }
            guard !box.isEmpty else { return wireframe }
            var radii = w.cornerRadii ?? Array(repeating: w.cornerRadius ?? 0, count: 4)
            guard radii.count == 4, clip.radii.count == 4 else { return wireframe }
            let pairs = [(box.minX, box.minY, clip.rect.minX, clip.rect.minY), (box.maxX, box.minY, clip.rect.maxX, clip.rect.minY),
                         (box.maxX, box.maxY, clip.rect.maxX, clip.rect.maxY), (box.minX, box.maxY, clip.rect.minX, clip.rect.maxY)]
            var shared = false
            for (i, (bx, by, cx, cy)) in pairs.enumerated()
            where abs(bx - cx) <= 0.5 && abs(by - cy) <= 0.5 && clip.radii[i] > radii[i] {
                radii[i] = clip.radii[i]
                shared = true
            }
            guard shared else { return wireframe }
            let (radius, perCorner) = Self.corners(radii, box)
            var rounded = ShapeWireframe(id: w.id, x: box.minX, y: box.minY, width: box.width, height: box.height,
                                         backgroundColor: w.backgroundColor, cornerRadius: radius, cornerRadii: perCorner,
                                         border: w.border, masked: w.masked, material: w.material, clip: w.clip,
                                         parentId: w.parentId, role: w.role)
            rounded.opacity = w.opacity
            return .shape(rounded)
        case .text(var t):
            if let color = s.textColor { t.textColor = color }
            return .text(t)
        case .image, .placeholder, .foreignSlot:
            return wireframe
        }
    }

    func shapeWireframe(_ box: CGRect, _ radii: [Double], fill: String? = nil, border: Border? = nil,
                                material: String? = nil, slot: String, _ ctx: MapperContext) -> Wireframe {
        let (radius, perCorner) = Self.corners(radii, box)
        return .shape(ShapeWireframe(id: ctx.id(for: slot), x: box.minX, y: box.minY, width: box.width,
                                     height: box.height, backgroundColor: fill, cornerRadius: radius,
                                     cornerRadii: perCorner, border: border, material: material))
    }

    static func corners(_ radii: [Double], _ box: CGRect) -> (radius: Double?, radii: [Double]?) {
        let cap = Double(min(box.width, box.height)) / 2
        let r = radii.map { $0 < 0.5 ? 0 : min($0, cap) }
        guard let hi = r.max(), let lo = r.min(), hi > 0 else { return (nil, nil) }
        return hi - lo <= 0.5 ? (hi, nil) : (nil, r)
    }

    static func scale(_ t: CGAffineTransform) -> Double { Double(abs(t.a * t.d - t.b * t.c)).squareRoot() }

    static func paintColor(_ paint: Any?) -> ResolvedColor? {
        if let color = ResolvedColor.read(Reflect.path(paint, "color", "base")) ?? ResolvedColor.read(paint) { return color }
        return (Reflect.path(paint, "gradient", "stops") as? [Any])?.first
            .flatMap { ResolvedColor.read(Reflect.field($0, "color")) }
    }

    static func firstPaintHex(_ list: Any?) -> String? {
        for item in DisplayList.items(list) {
            switch item.value {
            case .content(.color(let color?))?: return color.replayHex
            case .content(.shape(_, let paint, _, _))?: if let color = paintColor(paint) { return color.replayHex }
            case .effect(_, let children)?: if let hex = firstPaintHex(children) { return hex }
            default: continue
            }
        }
        return nil
    }

    static func maskGlyphs(_ list: Any?) -> String? {
        for item in DisplayList.items(list) {
            switch item.value {
            case .content(.text)?: return "text"
            case .content(.drawing)?: return "drawing"
            case .effect(_, let children)?: if let glyphs = maskGlyphs(children) { return glyphs }
            default: continue
            }
        }
        return nil
    }
}

@available(iOS 15, *)
@MainActor
enum ShapeGeometry {
    static var probes = 0

    enum Fit { case box([Double]), ring(width: Double, radii: [Double]) }

    static func fit(_ path: Path, eoFill: Bool) -> Fit? {
        if let radii = cornerRadii(path, eoFill: eoFill) { return .box(radii) }
        return ring(path, eoFill: eoFill).map { .ring(width: $0.width, radii: $0.radii) }
    }

    static func cornerRadii(_ path: Path, eoFill: Bool) -> [Double]? {
        let b = path.boundingRect
        guard b.width > 0, b.height > 0, b.width.isFinite, b.height.isFinite else { return nil }
        let cap = Double(min(b.width, b.height)) / 2
        switch DisplayList.shapeKind(path) {
        case ("rect", _): return [0, 0, 0, 0]
        case ("ellipse", _): return Array(repeating: cap, count: 4)
        case ("roundedRect", let radii?) where Set(radii).count == 1 || radii.allSatisfy({ $0 <= cap }): return capsule(radii, cap)
        case ("roundedRect", _?), ("path", _): break
        default: return nil
        }
        guard subpaths(path) == 1 else { return nil }
        let inside = hitTest(path, eoFill)
        guard let radii = cornerProbe(b, inside), radii.allSatisfy({ $0 <= cap * 1.05 + 0.5 }),
              edgesHug(b, radii, inside) else { return nil }
        return capsule(radii, cap)
    }

    private static func capsule(_ radii: [Double], _ cap: Double) -> [Double] {
        if #unavailable(iOS 16), radii.allSatisfy({ $0 >= cap * 0.85 }) { return Array(repeating: cap, count: 4) }
        return radii
    }

    static func ring(_ path: Path, eoFill: Bool) -> (width: Double, radii: [Double])? {
        let b = path.boundingRect
        let half = min(b.width, b.height) / 2
        guard half > 1, half.isFinite, subpaths(path) == 2 else { return nil }
        let inside = hitTest(path, eoFill)
        guard !inside(CGPoint(x: b.midX, y: b.midY)) else { return nil }
        let mids = [(CGPoint(x: b.midX, y: b.minY), CGVector(dx: 0, dy: 1)), (CGPoint(x: b.maxX, y: b.midY), CGVector(dx: -1, dy: 0)),
                    (CGPoint(x: b.midX, y: b.maxY), CGVector(dx: 0, dy: -1)), (CGPoint(x: b.minX, y: b.midY), CGVector(dx: 1, dy: 0))]
        var widths: [CGFloat] = []
        for (o, n) in mids {
            guard let w = firstDepth(half, { !inside(CGPoint(x: o.x + n.dx * $0, y: o.y + n.dy * $0)) }), w > 0.1 else { return nil }
            widths.append(w)
        }
        let parts = contours(path)
        guard parts.count == 2 else { return nil }
        let outer = parts[0].boundingRect.width >= parts[1].boundingRect.width ? parts[0] : parts[1]
        guard let lo = widths.min(), let hi = widths.max(), hi - lo <= max(0.5, 0.15 * hi), hi < half,
              let radii = cornerProbe(b, hitTest(outer, false)) else { return nil }
        return (Double(widths.reduce(0, +) / 4), radii)
    }

    private static func cornerProbe(_ b: CGRect, _ inside: (CGPoint) -> Bool) -> [Double]? {
        let limit = min(b.width, b.height) / 2
        var radii: [Double] = []
        for (x, y, dx, dy) in [(b.minX, b.minY, 1.0, 1.0), (b.maxX, b.minY, -1, 1), (b.maxX, b.maxY, -1, -1), (b.minX, b.maxY, 1, -1)] {
            guard let s = firstDepth(limit, { inside(CGPoint(x: x + dx * $0, y: y + dy * $0)) }) else { return nil }
            radii.append(Double(s) / (1 - 1 / 2.0.squareRoot()))
        }
        return radii
    }

    private static func edgesHug(_ b: CGRect, _ r: [Double], _ inside: (CGPoint) -> Bool) -> Bool {
        let sides = [(CGPoint(x: b.minX, y: b.minY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1), r[0], r[1], b.width),
                     (CGPoint(x: b.maxX, y: b.minY), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0), r[1], r[2], b.height),
                     (CGPoint(x: b.maxX, y: b.maxY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1), r[2], r[3], b.width),
                     (CGPoint(x: b.minX, y: b.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0), r[3], r[0], b.height)]
        for (o, d, n, from, to, length) in sides {
            let a = CGFloat(from), z = length - CGFloat(to)
            let samples: [CGFloat] = z - a > 1 ? [0.25, 0.5, 0.75].map { a + (z - a) * $0 } : [length / 2]
            for t in samples {
                if !inside(CGPoint(x: o.x + d.dx * t + n.dx * 0.5, y: o.y + d.dy * t + n.dy * 0.5)) { return false }
            }
        }
        return true
    }

    private static func firstDepth(_ limit: CGFloat, _ hit: (CGFloat) -> Bool) -> CGFloat? {
        var lo: CGFloat = 0.05
        if hit(lo) { return 0 }
        var hi = limit
        if !hit(limit) {
            let step = max(0.5, limit / 24)
            hi = lo
            while true {
                hi = min(limit, lo + step)
                if hit(hi) { break }
                if hi >= limit { return nil }
                lo = hi
            }
        }
        for _ in 0..<10 {
            let mid = (lo + hi) / 2
            if hit(mid) { hi = mid } else { lo = mid }
        }
        return hi
    }

    private static func hitTest(_ path: Path, _ eoFill: Bool) -> (CGPoint) -> Bool {
        probes += 1
        let cg = path.cgPath, rule: CGPathFillRule = eoFill ? .evenOdd : .winding
        return { cg.contains($0, using: rule) }
    }

    private static func contours(_ path: Path) -> [Path] {
        var parts: [Path] = []
        path.forEach { element in
            if case .move = element { parts.append(Path()) }
            guard !parts.isEmpty else { return }
            switch element {
            case .move(let p): parts[parts.count - 1].move(to: p)
            case .line(let p): parts[parts.count - 1].addLine(to: p)
            case .quadCurve(let p, let c): parts[parts.count - 1].addQuadCurve(to: p, control: c)
            case .curve(let p, let c1, let c2): parts[parts.count - 1].addCurve(to: p, control1: c1, control2: c2)
            case .closeSubpath: parts[parts.count - 1].closeSubpath()
            }
        }
        return parts
    }

    private static func subpaths(_ path: Path) -> Int {
        var count = 0
        path.forEach { if case .move = $0 { count += 1 } }
        return count
    }
}
