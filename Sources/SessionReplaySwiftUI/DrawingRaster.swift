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

@available(iOS 15, *)
extension DisplayList {
    @MainActor struct Drawing {
        let contents: NSObject
        let origin: CGPoint

        static let render = NSSelectorFromString("renderInContext:options:")
        private static let boundingRect = NSSelectorFromString("boundingRect")
        private static let rbClass: AnyClass? = NSClassFromString("RBMovedDisplayListContents")

        init?(_ payload: Any?) {
            guard let contents = Reflect.index(payload, 0) as? NSObject, let rb = Self.rbClass,
                  type(of: contents).isSubclass(of: rb), contents.responds(to: Self.render),
                  contents.responds(to: Self.boundingRect) else { return nil }
            self.contents = contents
            origin = Reflect.index(payload, 1) as? CGPoint ?? .zero
        }

        var bounds: CGRect? {
            guard let r = contents.value(forKey: "boundingRect") as? CGRect, !r.isEmpty,
                  [r.minX, r.minY, r.width, r.height].allSatisfy(\.isFinite) else { return nil }
            return r
        }
    }
}

@available(iOS 15, *)
struct ColorMatrix: Hashable {
    let m: [Float]

    @MainActor init?(filter: Any?) {
        guard let (kind, value) = Reflect.enumCase(filter) else { return nil }
        switch kind {
        case "colorMultiply":
            guard let c = ResolvedColor.read(value) ?? ResolvedColor.read(Reflect.field(value, "base")) else { return nil }
            m = [c.red, 0, 0, 0, 0, 0, c.green, 0, 0, 0, 0, 0, c.blue, 0, 0, 0, 0, 0, c.opacity, 0]
        case "vibrantColorMatrix", "colorMatrix":
            let matrix = kind == "colorMatrix" ? value : Reflect.field(value, "matrix")
            let m = (1...4).flatMap { r in (1...5).map { Reflect.field(matrix, "m\(r)\($0)") as? Float } }.compactMap { $0 }
            guard m.count == 20 else { return nil }
            self.m = m
        default:
            return nil
        }
    }

    var simd: (rows: [SIMD4<Float>], bias: SIMD4<Float>) {
        ((0..<4).map { r in SIMD4<Float>(m[r * 5], m[r * 5 + 1], m[r * 5 + 2], m[r * 5 + 3]) },
         SIMD4<Float>(m[4], m[9], m[14], m[19]))
    }

    static func step(_ v: SIMD4<Float>, _ m: (rows: [SIMD4<Float>], bias: SIMD4<Float>)) -> SIMD4<Float> {
        (SIMD4((m.rows[0] * v).sum(), (m.rows[1] * v).sum(), (m.rows[2] * v).sum(), (m.rows[3] * v).sum()) + m.bias)
            .clamped(lowerBound: .zero, upperBound: .one)
    }

    static func apply(_ filters: [ColorMatrix], to c: ResolvedColor) -> ResolvedColor {
        guard !filters.isEmpty else { return c }
        let v = filters.reversed().reduce(SIMD4(c.red, c.green, c.blue, c.opacity)) { step($0, $1.simd) }
        return ResolvedColor(colorSpace: .sRGB, red: v.x, green: v.y, blue: v.z, opacity: v.w)
    }
}

@available(iOS 15, *)
@MainActor
enum DrawingRaster {
    static let ops: Set<String> = [
        "display-list", "layer", "contents", "draw", "draw-layer", "CTM", "transform", "clip", "path", "stroked-path",
        "rect", "stroked-rect", "ellipse", "circle", "color", "headroom", "alpha", "blend", "line-width", "dash",
        "corner-radius", "corner-style", "axial-gradient", "radial-gradient", "conic-gradient", "color-space",
        "start-point", "end-point", "center", "start-center", "start-radius", "end-radius", "angle",
        "filters", "blur", "radius", "color-matrix", "color-multiply",
    ]

    static func drawsNoText(_ description: String) -> Bool {
        guard description.hasPrefix("(display-list") else { return false }
        let bytes = Array(description.utf8)
        var i = 0, quoted = false
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "\\") where quoted: i += 1
            case UInt8(ascii: "\""): quoted.toggle()
            case UInt8(ascii: "(") where !quoted:
                var end = i + 1
                while end < bytes.count, !" \n\t()\"".utf8.contains(bytes[end]) { end += 1 }
                guard ops.contains(String(decoding: bytes[(i + 1)..<end], as: UTF8.self)) else { return false }
                i = end - 1
            default: break
            }
            i += 1
        }
        return !quoted
    }

    final class Verdict {
        let textFree: Bool, digest: Int
        let text: (lines: [DrawingText.Line], fills: [DrawingText.Fill], opaque: Bool)?
        @MainActor init(_ description: String) {
            DrawingRaster.classified += 1
            textFree = DrawingRaster.drawsNoText(description)
            digest = description.hashValue
            text = textFree ? nil : DrawingText.lines(description)
        }
    }
    static var classified = 0
    private static let verdicts = NSMapTable<NSObject, Verdict>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                               valueOptions: .strongMemory)
    @MainActor private struct Caches {
        var raster = MainRaster<String>()
        var recent: [String: (time: CFTimeInterval, verdict: Verdict)] = [:]
    }
    private static let caches = PerEncoder { Caches() }

    static func resetCaches() { caches.resetAll() }

    private static var hooked = false
    static func releaseAtShutdown() {
        guard !hooked else { return }
        hooked = true
        ImageEncoder.onClose.append { encoder in caches.reset(encoder); PathRaster.reset(encoder) }
    }

    static var pinned: Set<String> { Set(caches.live.flatMap(\.raster.pinned)) }
    static func pinned(for encoder: ImageEncoder) -> Set<String> { caches[encoder].raster.pinned }

    static func verdict(_ contents: NSObject, slot: String, _ encoder: ImageEncoder) -> (verdict: Verdict, own: Bool) {
        if let hit = verdicts.object(forKey: contents) { return (hit, true) }
        let now = CACurrentMediaTime()
        if let last = caches[encoder].recent[slot], now - last.time < 0.3, !caches[encoder].raster.refused(slot) {
            return (last.verdict, false)
        }
        let verdict = Verdict(RBDescription.of(contents) ?? "")
        verdicts.setObject(verdict, forKey: contents)
        if caches[encoder].recent.count >= 512 { caches[encoder].recent.removeAll() }
        caches[encoder].recent[slot] = (now, verdict)
        return (verdict, true)
    }

    static func token(_ drawing: DisplayList.Drawing, _ verdict: (verdict: Verdict, own: Bool), rect: CGRect, scale: CGFloat,
                      filters: [ColorMatrix], slot: String, id: Int, _ format: ImageEncoder.Format,
                      _ ctx: MapperContext) -> String? {
        guard verdict.own else { return caches[ctx.encoder].raster.answer(nil, slot: slot, ctx, id: id, format: format) { nil } }
        let w = min(ImageEncoder.maxEdge, Int((rect.width * scale).rounded(.up)))
        let h = min(ImageEncoder.maxEdge, Int((rect.height * scale).rounded(.up)))
        let key = "\(verdict.verdict.digest)/\(w)x\(h)/\(filters.hashValue)"
        return caches[ctx.encoder].raster.answer(key, slot: slot, ctx, id: id, format: format, drawnBytes: w * h * 4) {
            () -> (@Sendable () -> CGImage?)? in
            guard let image = rasterize(drawing, rect, w, h, scale) else { return nil }
            return { filtered(image, filters) }
        }
    }

    private typealias Render = @convention(c) (NSObject, Selector, CGContext, NSDictionary) -> Void

    private static func rasterize(_ drawing: DisplayList.Drawing, _ rect: CGRect, _ w: Int, _ h: Int,
                                  _ scale: CGFloat) -> CGImage? {
        guard w > 0, h > 0, let c = context(w, h) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: scale, y: -scale)
        c.translateBy(x: -rect.minX, y: -rect.minY)
        let render = unsafeBitCast(drawing.contents.method(for: DisplayList.Drawing.render), to: Render.self)
        render(drawing.contents, DisplayList.Drawing.render, c, ["rasterizationscale": scale] as NSDictionary)
        return c.makeImage()
    }

    nonisolated private static func filtered(_ image: CGImage, _ filters: [ColorMatrix]) -> CGImage? {
        guard !filters.isEmpty else { return image }
        guard let c = context(image.width, image.height), let data = c.data else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        apply(filters, data.assumingMemoryBound(to: UInt8.self), image.width * image.height)
        return c.makeImage()
    }

    nonisolated static func context(_ w: Int, _ h: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    nonisolated private static func apply(_ filters: [ColorMatrix], _ p: UnsafeMutablePointer<UInt8>, _ count: Int) {
        let matrices = filters.reversed().map(\.simd)
        for o in stride(from: 0, to: count * 4, by: 4) where p[o + 3] > 0 {
            let a = Float(p[o + 3]) / 255
            var v = SIMD4<Float>(Float(p[o]) / 255 / a, Float(p[o + 1]) / 255 / a, Float(p[o + 2]) / 255 / a, a)
            for m in matrices { v = ColorMatrix.step(v, m) }
            p[o] = UInt8(v.x * v.w * 255 + 0.5); p[o + 1] = UInt8(v.y * v.w * 255 + 0.5)
            p[o + 2] = UInt8(v.z * v.w * 255 + 0.5); p[o + 3] = UInt8(v.w * 255 + 0.5)
        }
    }
}

@available(iOS 15, *)
extension DisplayListWalk {
    func drawing(_ d: DisplayList.Drawing, box: CGRect, local: CGAffineTransform, slot: String,
                 _ ctx: MapperContext) -> [Wireframe] {
        let fallback = placeholder("drawing", box, slot, ctx)
        guard var rect = d.bounds else { return [fallback] }
        if #unavailable(iOS 17) {
            let frame = box.offsetBy(dx: -ctx.x, dy: -ctx.y).applying(local.inverted())
                .offsetBy(dx: d.origin.x, dy: d.origin.y)
            let held = rect.intersection(frame)
            guard !held.isEmpty else { return [fallback] }
            if rect.width - held.width > 0.5 || rect.height - held.height > 0.5 { rect = held }
        }
        let key = "\(ObjectIdentifier(host))|\(slot)"
        let verdict = DrawingRaster.verdict(d.contents, slot: key, ctx.encoder)
        let drawn = toRoot(rect.offsetBy(dx: -d.origin.x, dy: -d.origin.y).applying(local))
        let large = drawn.width >= 100 || drawn.height >= 100
        let imageMasked = ctx.maskImage(isLarge: large)
        let format: ImageEncoder.Format = large ? .webp : .png
        if let text = verdict.verdict.text {
            let boxes = text.fills.map { toRoot($0.rect.offsetBy(dx: -d.origin.x, dy: -d.origin.y).applying(local)) }
            let under: [Wireframe]
            if text.opaque {
                under = [fallback]
            } else if imageMasked, let box = boxes.first.map({ boxes.reduce($0) { $0.union($1) } }) {
                under = [.image(ImageWireframe(id: ctx.id(for: slot), x: box.minX, y: box.minY, width: box.width,
                                               height: box.height, masked: true))]
            } else {
                under = zip(text.fills, boxes).enumerated().map { i, fill in
                    shapeWireframe(fill.1, Array(repeating: Double(fill.0.radius) * Self.scale(local), count: 4),
                                   fill: ColorMatrix.apply(mapping.filters, to: fill.0.color).replayHex,
                                   slot: i == 0 ? slot : "\(slot):f\(i)", ctx)
                }
            }
            return under + glyphText(text.lines, ink: rect, origin: d.origin, local: local,
                                     slot: under.isEmpty ? slot : slot + ":t", ctx)
        }
        guard verdict.verdict.textFree else { return [fallback] }
        if imageMasked {
            return [.image(ImageWireframe(id: ctx.id(for: slot), x: drawn.minX, y: drawn.minY, width: drawn.width,
                                          height: drawn.height, masked: true))]
        }
        let screen = host.traitCollection.displayScale > 0 ? host.traitCollection.displayScale : 2
        let scale = min(screen * CGFloat(Self.scale(local)), 1024 / max(rect.width, rect.height))
        guard scale.isFinite, scale > 0 else { return [fallback] }
        guard let id = DrawingRaster.token(d, verdict, rect: rect, scale: scale, filters: mapping.filters, slot: key,
                                           id: ctx.id(for: slot), format, ctx) else { return [] }
        return [.image(ImageWireframe(id: ctx.id(for: slot), x: drawn.minX, y: drawn.minY, width: drawn.width,
                                      height: drawn.height, resourceId: id, mimeType: format.mimeType, scaleType: "fill"))]
    }
}

@MainActor
final class PerEncoder<Value> {
    private final class Entry {
        weak var encoder: ImageEncoder?
        var value: Value
        init(_ encoder: ImageEncoder, _ value: Value) { self.encoder = encoder; self.value = value }
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private let empty: @MainActor () -> Value

    nonisolated init(_ empty: @escaping @MainActor () -> Value) { self.empty = empty }

    subscript(encoder: ImageEncoder) -> Value {
        get { entry(encoder).value }
        _modify { let e = entry(encoder); yield &e.value }
    }

    func reset(_ encoder: ImageEncoder) { entries[ObjectIdentifier(encoder)] = nil }
    func resetAll() { entries = [:] }
    var live: [Value] { entries.values.filter { $0.encoder != nil }.map(\.value) }

    private func entry(_ encoder: ImageEncoder) -> Entry {
        let key = ObjectIdentifier(encoder)
        if let e = entries[key], e.encoder === encoder { return e }
        entries = entries.filter { $0.value.encoder != nil }
        let e = Entry(encoder, empty())
        entries[key] = e
        return e
    }
}

@available(iOS 15, *)
@MainActor
struct MainRaster<Key: Hashable> {
    private struct Slot {
        var current: (key: Key, format: ImageEncoder.Format, bitmap: @Sendable () -> CGImage?, drawnBytes: Int)?
        var time = -CFTimeInterval.infinity
        var refused = false
        var asked = -CFTimeInterval.infinity
        var token: String?
    }
    private var slots: [String: Slot] = [:]
    private var swept = -CFTimeInterval.infinity

    mutating func answer(_ key: Key?, slot: String, _ ctx: MapperContext, id: Int, format: ImageEncoder.Format = .png,
                         drawnBytes: Int = 0, budgeted: Bool = true,
                         render: () -> (@Sendable () -> CGImage?)?) -> String? {
        DrawingRaster.releaseAtShutdown()
        let now = CACurrentMediaTime()
        if now - swept >= 0.5 {
            slots = slots.filter { now - $0.value.asked < 0.5 }
            swept = now
        }
        slots[slot, default: Slot()].asked = now
        if let current = slots[slot]?.current, current.format != format { slots[slot]?.current = nil }
        let pending = slots[slot]?.token.map { ctx.encoder.isPending(token: $0) } ?? false
        if let key, !pending, slots[slot]?.current?.key != key, now - (slots[slot]?.time ?? -.infinity) >= 0.3 {
            if let bitmap = budgeted ? ctx.encoder.raster(slot: id, render) : render() {
                slots[slot, default: Slot()].time = now
                slots[slot]?.refused = false
                slots[slot]?.current = (key, format, bitmap, drawnBytes)
            } else {
                slots[slot, default: Slot()].refused = true
            }
        }
        guard let current = slots[slot]?.current else { return nil }
        let token = ctx.encoder.token(current.key, anchor: nil, slot: id, out: ctx.resources, format: format,
                                      drawnBytes: current.drawnBytes, bitmap: current.bitmap)
        slots[slot]?.token = token
        return token
    }

    func refused(_ slot: String) -> Bool { slots[slot]?.refused ?? false }

    func currentKey(_ slot: String) -> Key? { slots[slot]?.current?.key }

    var pinned: Set<String> { Set(slots.filter { $0.value.current != nil }.keys) }
}
