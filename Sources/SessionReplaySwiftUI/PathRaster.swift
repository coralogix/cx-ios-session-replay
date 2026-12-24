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
@MainActor
enum PathRaster {
    private static let rasters = PerEncoder { MainRaster<Key>() }

    static func resetCaches() { rasters.resetAll() }
    static func reset(_ encoder: ImageEncoder) { rasters.reset(encoder) }

    static var pinned: Set<String> { Set(rasters.live.flatMap(\.pinned)) }
    static func pinned(for encoder: ImageEncoder) -> Set<String> { rasters[encoder].pinned }

    static func wireframe(_ path: Path, color: ResolvedColor, eoFill: Bool, local: CGAffineTransform,
                          slot: String, recent throttle: String, _ ctx: MapperContext) -> [Wireframe]? {
        let drawn = path.applying(CGAffineTransform(a: local.a, b: local.b, c: local.c, d: local.d, tx: 0, ty: 0))
        var bounds = drawn.boundingRect
        if !bounds.width.isFinite || !bounds.height.isFinite { bounds = drawn.cgPath.boundingBoxOfPath }
        guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let box = bounds.offsetBy(dx: local.tx + ctx.x, dy: local.ty + ctx.y)
        let large = bounds.width >= 100 || bounds.height >= 100
        if ctx.maskImage(isLarge: large) {
            return [.image(ImageWireframe(id: ctx.id(for: slot), x: box.minX, y: box.minY, width: box.width,
                                          height: box.height, masked: true))]
        }
        let shape = drawn.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let scale = min(UIGraphicsImageRendererFormat.preferred().scale, 1024 / max(bounds.width, bounds.height))
        let (w, h) = ImageEncoder.cappedSize(Int((bounds.width * scale).rounded(.up)), Int((bounds.height * scale).rounded(.up)))
        let format: ImageEncoder.Format = large ? .webp : .png
        let fill = color.uiColor.cgColor
        let token = rasters[ctx.encoder].answer(Key(hash: key(shape, color, eoFill), bounds: bounds), slot: throttle, ctx,
                                  id: ctx.id(for: slot), format: format,
                                  drawnBytes: w * h * 4, budgeted: false) {
            () -> (@Sendable () -> CGImage?)? in
            let size = bounds.size
            return {
                guard let c = DrawingRaster.context(w, h) else { return nil }
                c.translateBy(x: 0, y: CGFloat(h))
                c.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
                c.addPath(shape.cgPath)
                c.setFillColor(fill)
                c.fillPath(using: eoFill ? .evenOdd : .winding)
                return c.makeImage()
            }
        }
        guard let token else { return [] }
        let drawnBounds = rasters[ctx.encoder].currentKey(throttle)?.bounds ?? bounds
        let shown = drawnBounds.offsetBy(dx: local.tx + ctx.x, dy: local.ty + ctx.y)
        return [.image(ImageWireframe(id: ctx.id(for: slot), x: shown.minX, y: shown.minY, width: shown.width,
                                      height: shown.height, resourceId: token, mimeType: format.mimeType, scaleType: "fill"))]
    }

    struct Key: Hashable {
        let hash: Int
        let bounds: CGRect
        static func == (a: Key, b: Key) -> Bool { a.hash == b.hash }
        func hash(into h: inout Hasher) { h.combine(hash) }
    }

    private static func key(_ shape: Path, _ color: ResolvedColor, _ eoFill: Bool) -> Int {
        var h = Hasher()
        h.combine(color.replayHex)
        h.combine(eoFill)
        shape.forEach { element in
            switch element {
            case .move(let p): h.combine(0); h.combine(p.x); h.combine(p.y)
            case .line(let p): h.combine(1); h.combine(p.x); h.combine(p.y)
            case .quadCurve(let p, let c): h.combine(2); h.combine(p.x); h.combine(p.y); h.combine(c.x); h.combine(c.y)
            case .curve(let p, let c1, let c2):
                h.combine(3); h.combine(p.x); h.combine(p.y)
                h.combine(c1.x); h.combine(c1.y); h.combine(c2.x); h.combine(c2.y)
            case .closeSubpath: h.combine(4)
            }
        }
        return h.finalize()
    }
}
