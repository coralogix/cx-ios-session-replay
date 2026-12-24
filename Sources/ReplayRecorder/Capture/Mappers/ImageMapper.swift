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

final class ImageMapper: WireframeMapper {
    let viewType: UIView.Type = UIImageView.self

    private struct CacheKey: Hashable {
        let image: ObjectIdentifier
        let tint: String?
        let width: Int
        let height: Int
        let format: ImageEncoder.Format
    }
    nonisolated init() {}

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        var out: [Wireframe] = []
        out += BackgroundShape.list(view, ctx, slot: WireframeIds.background).map(Wireframe.shape)
        if let imageView = view as? UIImageView, let content = content(imageView, ctx) {
            out.append(content)
        }
        return out
    }

    private func content(_ view: UIImageView, _ ctx: MapperContext) -> Wireframe? {
        guard let image = view.image else { return nil }
        guard !isDegenerateSlice(image) else { return nil }
        guard !isMask(image) else { return nil }
        let id = ctx.id(for: WireframeIds.content)

        let large = isLarge(image, view)
        if ctx.maskImage(isLarge: large) {
            return .image(ImageWireframe(
                id: id,
                x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
                cornerRadius: cornerRadius(view, ctx),
                masked: true
            ))
        }

        let format: ImageEncoder.Format = large ? .webp : .png
        let answer = hash(for: image, view, slot: id, format, ctx)
        let mimeType = answer == nil ? nil : format.mimeType
        if let drawn = drawnRect(view.contentMode, image, ctx) {
            return .image(ImageWireframe(
                id: id,
                x: drawn.origin.x, y: drawn.origin.y, width: drawn.width, height: drawn.height,
                resourceId: answer,
                mimeType: mimeType
            ))
        }
        return .image(ImageWireframe(
            id: id,
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            resourceId: answer,
            mimeType: mimeType,
            scaleType: scaleType(view.contentMode),
            cornerRadius: cornerRadius(view, ctx)
        ))
    }

    private func drawnRect(_ mode: UIView.ContentMode, _ image: UIImage, _ ctx: MapperContext) -> CGRect? {
        let w = Double(image.size.width)
        let h = Double(image.size.height)
        let x: Double
        switch mode {
        case .left, .topLeft, .bottomLeft: x = ctx.x
        case .right, .topRight, .bottomRight: x = ctx.x + ctx.width - w
        case .center, .top, .bottom: x = ctx.x + (ctx.width - w) / 2
        default: return nil
        }
        let y: Double
        switch mode {
        case .top, .topLeft, .topRight: y = ctx.y
        case .bottom, .bottomLeft, .bottomRight: y = ctx.y + ctx.height - h
        default: y = ctx.y + (ctx.height - h) / 2
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func hash(for image: UIImage, _ view: UIImageView, slot: Int, _ format: ImageEncoder.Format,
                      _ ctx: MapperContext) -> String? {
        let tint = templateTint(image, view)
        let sliced = image.capInsets != .zero || isTiled(image, view)
        let key = CacheKey(image: ObjectIdentifier(image), tint: tint?.replayHexRGBA,
                           width: sliced ? Int(ctx.width.rounded()) : 0,
                           height: sliced ? Int(ctx.height.rounded()) : 0, format: format)
        let box = sliced ? CGSize(width: ctx.width, height: ctx.height) : nil
        let traits = view.traitCollection
        return ctx.encoder.token(key, anchor: image, slot: slot, out: ctx.resources, lazyImage: true, format: format,
                                 bitmap: { Self.displayBitmap(image, tint: tint, box: box, traits: traits) })
    }

    private func isDegenerateSlice(_ image: UIImage) -> Bool {
        let caps = image.capInsets
        guard caps != .zero else { return false }
        return caps.left + caps.right >= image.size.width - 2
            || caps.top + caps.bottom >= image.size.height - 2
    }

    private func isMask(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        return cg.colorSpace == nil
    }

    nonisolated private static func displayBitmap(_ image: UIImage, tint: UIColor?, box: CGSize?,
                                                  traits: UITraitCollection) -> CGImage? {
        guard box != nil || tint != nil else { return ImageEncoder.bitmap(image, traits: traits) }
        let renderer = image.imageRendererFormat
        let s = renderer.scale
        let size = box.map {
            CGSize(width: max(1, ($0.width * s).rounded()) / s, height: max(1, ($0.height * s).rounded()) / s)
        } ?? image.size
        guard size.width > 0, size.height > 0 else { return ImageEncoder.bitmap(image, traits: traits) }
        let drawn = tint.map { image.withTintColor($0) } ?? image
        let pixels = (Int((size.width * s).rounded()), Int((size.height * s).rounded()))
        let capped = ImageEncoder.cappedSize(pixels.0, pixels.1)
        guard capped == pixels else {
            return ImageEncoder.render(pixels: capped, points: size, opaque: renderer.opaque, traits: traits) {
                drawn.draw(in: $0)
            }
        }
        var raster: UIImage?
        traits.performAsCurrent {
            raster = UIGraphicsImageRenderer(size: size, format: renderer).image { _ in
                drawn.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return raster?.cgImage
    }

    private func isCalendarNavGlyph(_ view: UIImageView) -> Bool {
        guard #available(iOS 16.0, *) else { return false }
        var ancestor = view.superview
        while let current = ancestor, !(current is UIButton) { ancestor = current.superview }
        guard let button = ancestor as? UIButton, button.configuration != nil, button.imageView === view
        else { return false }
        return button.replayHasAncestor(UICalendarView.self)
    }

    private func templateTint(_ image: UIImage, _ view: UIImageView) -> UIColor? {
        guard image.isSymbolImage || image.renderingMode == .alwaysTemplate else { return nil }
        let tint = (view.tintColor ?? .label).resolvedColor(with: view.traitCollection)
        if tint.replayIsNearWhite, view.replayIsUnderVibrancy {
            return UIColor.secondaryLabel.resolvedColor(with: view.traitCollection)
        }
        if #available(iOS 26.0, *) {
            let bar = view.replayBarChrome
            guard bar != nil || view.replayIsInGlassBarButton || isCalendarNavGlyph(view) else { return tint }
            let inherited = [Self.systemDefaultTint, bar?.tintColor ?? Self.systemDefaultTint]
                .map { $0.resolvedColor(with: view.traitCollection).replayHexRGBA.prefix(7) }
            if inherited.contains(tint.replayHexRGBA.prefix(7)) {
                return UIColor.label.resolvedColor(with: view.traitCollection)
                    .withAlphaComponent(tint.cgColor.alpha)
            }
        }
        return tint
    }

    private static let systemDefaultTint: UIColor = UIView().tintColor ?? .systemBlue

    private func isLarge(_ image: UIImage, _ view: UIView) -> Bool {
        let side = max(image.size.width, image.size.height)
        guard image.scale == 1 else { return side >= 100 }
        let screen = view.traitCollection.displayScale
        return side >= 100 * (screen > 0 ? screen : image.scale)
    }

    private func isTiled(_ image: UIImage, _ view: UIImageView) -> Bool {
        guard image.resizingMode == .tile, view.contentMode == .scaleToFill || view.contentMode == .redraw,
              let resizable = Self.resizableImageClass else { return false }
        return image.isKind(of: resizable)
    }

    private static let resizableImageClass: AnyClass? = NSClassFromString("_UIResizableImage")

    private func scaleType(_ mode: UIView.ContentMode) -> String {
        switch mode {
        case .scaleAspectFill: return "cover"
        case .scaleToFill, .redraw: return "fill"
        default: return "contain"
        }
    }

    private func cornerRadius(_ view: UIImageView, _ ctx: MapperContext) -> Double? {
        guard view.clipsToBounds, view.layer.cornerRadius > 0 else { return BackgroundShape.inheritedUniformRadius(view, ctx) }
        return Double(view.layer.cornerRadius)
    }
}
