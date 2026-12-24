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

final class SvgViewMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self
    var stopsTraversal: Bool { true }

    private static var verdicts: [ObjectIdentifier: Bool] = [:]

    private struct Entry {
        weak var view: UIView?
        var current: Picture?
        var token: String?
        var askedAt = 0
        var awaiting = false
        var generation = 0
    }

    private struct Picture {
        let key: Key
        let bytes: Data
        let format: ImageEncoder.Format
        let bitmap: @Sendable () -> CGImage?
    }

    private struct Key: Hashable {
        let view: ObjectIdentifier
        let generation: Int
    }

    private var shipped: [ObjectIdentifier: Entry] = [:]

    func matches(_ view: UIView) -> Bool {
        let key = ObjectIdentifier(type(of: view))
        if let hit = Self.verdicts[key] { return hit }
        var found = false
        var cls: AnyClass? = type(of: view)
        while let c = cls, !found {
            found = className(c) == "RNSVGSvgView"
            cls = class_getSuperclass(c)
        }
        Self.verdicts[key] = found
        return found
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        shipped = shipped.filter { $0.value.view != nil }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return [] }
        var out: [Wireframe] = BackgroundShape.list(view, ctx, slot: WireframeIds.background).map(Wireframe.shape)
        let id = ctx.id(for: WireframeIds.content)
        let large = size.width >= 100 || size.height >= 100
        if ctx.maskImage(isLarge: large) {
            out.append(.image(ImageWireframe(id: id, x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height, masked: true)))
            return out
        }
        let format: ImageEncoder.Format = large ? .webp : .png
        guard let picture = picture(of: view, slot: id, format, ctx) else { return out }
        let token = ctx.encoder.token(picture.key, anchor: view, slot: id, out: ctx.resources, format: format,
                                      drawnBytes: picture.bytes.count, bitmap: picture.bitmap)
        shipped[ObjectIdentifier(view)]?.token = token
        shipped[ObjectIdentifier(view)]?.askedAt = ctx.encoder.captures
        shipped[ObjectIdentifier(view)]?.awaiting = token.map { ctx.encoder.isPending(token: $0) } ?? false
        out.append(.image(ImageWireframe(
            id: id, x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height, resourceId: token,
            mimeType: token == nil ? nil : format.mimeType)))
        return out
    }

    private func picture(of view: UIView, slot: Int, _ format: ImageEncoder.Format, _ ctx: MapperContext) -> Picture? {
        let key = ObjectIdentifier(view)
        var entry = shipped[key] ?? Entry(view: view)
        defer { shipped[key] = entry }
        if entry.awaiting, !ctx.encoder.isScreenshotWalk, let pending = entry.current, pending.format == format,
           ctx.encoder.captures - entry.askedAt <= 1, entry.token.map(ctx.encoder.hasToken) == true { return pending }
        let renderer = UIGraphicsImageRendererFormat.preferred()
        renderer.opaque = false
        let drawn = ctx.encoder.raster(slot: slot) {
            cappedRaster(view.bounds.size, format: renderer) { view.draw(view.bounds) }
        }
        if let image = drawn, let raw = image.cgImage?.dataProvider?.data as Data?,
           raw != entry.current?.bytes || format != entry.current?.format {
            entry.generation += 1
            entry.current = Picture(key: Key(view: key, generation: entry.generation), bytes: raw, format: format,
                                    bitmap: { image.cgImage })
        }
        return entry.current?.format == format ? entry.current : nil
    }
}

@MainActor
func cappedRaster(_ size: CGSize, format: UIGraphicsImageRendererFormat, _ draw: () -> Void) -> UIImage {
    let pixels = (Int((size.width * format.scale).rounded(.up)), Int((size.height * format.scale).rounded(.up)))
    let capped = ImageEncoder.cappedSize(pixels.0, pixels.1)
    guard capped != pixels else { return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw() } }
    let exact = UIGraphicsImageRendererFormat()
    exact.scale = 1
    exact.opaque = format.opaque
    exact.preferredRange = format.preferredRange
    return UIGraphicsImageRenderer(size: CGSize(width: capped.0, height: capped.1), format: exact).image { context in
        context.cgContext.scaleBy(x: CGFloat(capped.0) / size.width, y: CGFloat(capped.1) / size.height)
        draw()
    }
}
