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
import CryptoKit

final class StepperMapper: WireframeMapper {
    let viewType: UIView.Type = UIStepper.self
    var stopsTraversal: Bool { true }

    private static let dividerSize = CGSize(width: 1, height: 16)

    private let spriteColors = SpriteColorCache()
    private var glyphCache: [String: (hash: String, size: CGSize)] = [:]

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let stepper = view as? UIStepper else { return [] }
        let masked = ctx.isTextMasked(.input)
        var out: [Wireframe] = []
        if let background = BackgroundShape.of(view, ctx, slot: WireframeIds.background) {
            out.append(.shape(background))
        }

        let sprites = spriteImages(stepper)
        out.append(.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.track),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: spriteColors.color(of: sprites.pill) ?? hex(.tertiarySystemFill, stepper),
            cornerRadius: observedPillRadius(stepper) ?? ctx.height / 2,
            masked: masked ? true : nil
        )))

        out.append(.shape(ShapeWireframe(
            id: ctx.id(for: "divider"),
            x: ctx.x + ctx.width / 2 - Double(Self.dividerSize.width) / 2,
            y: ctx.y + (ctx.height - Double(Self.dividerSize.height)) / 2,
            width: Double(Self.dividerSize.width), height: Double(Self.dividerSize.height),
            backgroundColor: spriteColors.color(of: sprites.divider) ?? hex(.separator, stepper),
            masked: masked ? true : nil
        )))

        let halfWidth = ctx.width / 2
        for (index, name) in ["minus", "plus"].enumerated() {
            if ctx.maskImage(isLarge: false) {
                guard let size = UIImage(systemName: name)?.size else { continue }
                out.append(.image(ImageWireframe(
                    id: ctx.id(for: name),
                    x: ctx.x + Double(index) * halfWidth + (halfWidth - Double(size.width)) / 2,
                    y: ctx.y + (ctx.height - Double(size.height)) / 2,
                    width: Double(size.width), height: Double(size.height),
                    masked: true
                )))
                continue
            }
            let dimmed = masked || isDimmed(stepper, minusSide: index == 0)
            let color = (dimmed ? UIColor.tertiaryLabel : .label)
                .resolvedColor(with: stepper.traitCollection)
            let cacheKey = dimmed ? "\(name)-dimmed" : name
            guard let glyph = glyphArt(name, cacheKey: cacheKey, color: color, ctx: ctx) else { continue }
            out.append(.image(ImageWireframe(
                id: ctx.id(for: name),
                x: ctx.x + Double(index) * halfWidth + (halfWidth - Double(glyph.size.width)) / 2,
                y: ctx.y + (ctx.height - Double(glyph.size.height)) / 2,
                width: Double(glyph.size.width), height: Double(glyph.size.height),
                resourceId: glyph.hash,
                mimeType: "image/png",
                scaleType: "contain"
            )))
        }
        return out
    }

    private func observedPillRadius(_ stepper: UIStepper) -> Double? {
        var found: Double?
        func walk(_ view: UIView) {
            guard found == nil else { return }
            if view !== stepper, view.clipsToBounds, view.layer.cornerRadius > 0 {
                found = Double(view.layer.cornerRadius)
                return
            }
            view.subviews.forEach(walk)
        }
        walk(stepper)
        return found
    }

    private func spriteImages(_ stepper: UIStepper) -> (pill: UIImage?, divider: UIImage?) {
        var pill: UIImage?
        var divider: UIImage?
        func walk(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0 else { return }
            if let imageView = view as? UIImageView, let image = imageView.image,
               !image.isSymbolImage, image.cgImage != nil {
                if image.size.width > 1 {
                    if pill == nil { pill = image }
                } else if image.size.width == 1, divider == nil {
                    divider = image
                }
            }
            view.subviews.forEach(walk)
        }
        walk(stepper)
        return (pill, divider)
    }

    private func isDimmed(_ stepper: UIStepper, minusSide: Bool) -> Bool {
        guard stepper.isEnabled else { return true }
        guard !stepper.wraps else { return false }
        return minusSide ? stepper.value <= stepper.minimumValue
                         : stepper.value >= stepper.maximumValue
    }

    private func glyphArt(_ name: String, cacheKey: String, color: UIColor,
                          ctx: MapperContext) -> (hash: String, size: CGSize)? {
        if let cached = glyphCache[cacheKey] { return cached }
        guard let symbol = UIImage(systemName: name)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: symbol.size, format: format).image { _ in
            symbol.draw(in: CGRect(origin: .zero, size: symbol.size))
        }
        guard let bytes = image.pngData() else { return nil }
        let hash = md5Hex(bytes)
        ctx.resources.write(hash: hash, mimeType: "image/png", bytes: bytes)
        let entry = (hash: hash, size: symbol.size)
        glyphCache[cacheKey] = entry
        return entry
    }

    private func hex(_ color: UIColor, _ view: UIView) -> String {
        color.resolvedColor(with: view.traitCollection).replayHexRGBA
    }
}

private func md5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
