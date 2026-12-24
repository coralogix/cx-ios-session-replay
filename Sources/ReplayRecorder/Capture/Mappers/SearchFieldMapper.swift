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

final class SearchFieldMapper: WireframeMapper {
    let viewType: UIView.Type = UITextField.self
    var stopsTraversal: Bool { true }

    private let text = TextMapper()

    private struct IconKey: Hashable {
        let image: ObjectIdentifier
        let tint: String?
    }
    private var iconCache: [IconKey: (image: UIImage, hash: String)] = [:]

    func matches(_ view: UIView) -> Bool { view is UISearchTextField }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let field = view as? UITextField else { return [] }
        var out: [Wireframe] = []
        if let platter = platter(field, ctx) { out.append(.shape(platter)) }
        out.append(contentsOf: text.map(field, ctx))
        out.append(contentsOf: icons(field, ctx))
        return out
    }

    private func platter(_ field: UITextField, _ ctx: MapperContext) -> ShapeWireframe? {
        guard let chrome = fillingColoredSubview(of: field, in: field) else {
            return glassPlatter(field, ctx)
        }
        return ShapeWireframe(
            id: ctx.id(for: "platter"),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: BackgroundShape.fillHex(chrome),
            cornerRadius: platterRadius(chrome, ctx),
            border: BackgroundShape.borderOf(chrome)
        )
    }

    private func glassPlatter(_ field: UITextField, _ ctx: MapperContext) -> ShapeWireframe? {
        guard #available(iOS 26.0, *) else { return nil }
        return ShapeWireframe(
            id: ctx.id(for: "platter"),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: UIColor.systemBackground
                .resolvedColor(with: field.traitCollection).withAlphaComponent(0.65).replayHexRGBA,
            cornerRadius: min(ctx.width, ctx.height) / 2,
            material: "elevated-blur"
        )
    }

    private func fillingColoredSubview(of view: UIView, in field: UIView) -> UIView? {
        for sub in view.subviews where !sub.isHidden && sub.alpha >= 0.02 && fills(sub, field) {
            if BackgroundShape.fillHex(sub) != nil { return sub }
            if let deeper = fillingColoredSubview(of: sub, in: field) { return deeper }
        }
        return nil
    }

    private func fills(_ view: UIView, _ field: UIView) -> Bool {
        let frame = view.convert(view.bounds, to: field)
        return abs(frame.minX - field.bounds.minX) <= 1
            && abs(frame.minY - field.bounds.minY) <= 1
            && abs(frame.width - field.bounds.width) <= 2
            && abs(frame.height - field.bounds.height) <= 2
    }

    private func platterRadius(_ chrome: UIView, _ ctx: MapperContext) -> Double? {
        let radius = Double(chrome.layer.cornerRadius)
        guard radius > 0 else { return nil }
        let capsule = min(ctx.width, ctx.height) / 2
        return radius.isFinite ? min(radius, capsule) : capsule
    }

    private func icons(_ field: UITextField, _ ctx: MapperContext) -> [Wireframe] {
        var candidates: [(view: UIView, slot: String)] = []
        if let left = field.leftView { candidates.append((left, "icon-left")) }
        if let right = field.rightView { candidates.append((right, "icon-right")) }
        if let clear = field.subviews.first(where: {
            $0 is UIButton && $0 !== field.leftView && $0 !== field.rightView
        }) {
            candidates.append((clear, "icon-clear"))
        }

        return candidates.compactMap { candidate in
            guard candidate.view.superview != nil, !candidate.view.isHidden,
                  candidate.view.alpha >= 0.02 else { return nil }
            guard let sprite = spriteView(of: candidate.view), let image = sprite.image else { return nil }
            let box = sprite.convert(sprite.bounds, to: field)
            guard box.width > 0, box.height > 0 else { return nil }
            if ctx.maskImage(isLarge: false) {
                return .image(ImageWireframe(
                    id: ctx.id(for: candidate.slot),
                    x: ctx.x + Double(box.minX), y: ctx.y + Double(box.minY),
                    width: Double(box.width), height: Double(box.height),
                    masked: true
                ))
            }
            guard let hash = iconHash(image, tint: iconTint(image, sprite), ctx) else { return nil }
            return .image(ImageWireframe(
                id: ctx.id(for: candidate.slot),
                x: ctx.x + Double(box.minX), y: ctx.y + Double(box.minY),
                width: Double(box.width), height: Double(box.height),
                resourceId: hash, mimeType: "image/png", scaleType: "contain"
            ))
        }
    }

    private func spriteView(of view: UIView) -> UIImageView? {
        if let imageView = view as? UIImageView { return imageView }
        return (view as? UIButton)?.imageView
    }

    private func iconTint(_ image: UIImage, _ view: UIImageView) -> UIColor? {
        guard image.renderingMode != .alwaysOriginal else { return nil }
        guard image.isSymbolImage || image.renderingMode == .alwaysTemplate else { return nil }
        return (view.tintColor ?? .label).resolvedColor(with: view.traitCollection)
    }

    private func iconHash(_ image: UIImage, tint: UIColor?, _ ctx: MapperContext) -> String? {
        let key = IconKey(image: ObjectIdentifier(image), tint: tint?.replayHexRGBA)
        if let cached = iconCache[key] { return cached.hash }
        let bytes: Data?
        if let tint {
            bytes = UIGraphicsImageRenderer(size: image.size, format: image.imageRendererFormat).image { _ in
                image.withTintColor(tint).draw(in: CGRect(origin: .zero, size: image.size))
            }.pngData()
        } else {
            bytes = image.pngData()
        }
        guard let bytes else { return nil }
        let hash = md5Hex(bytes)
        ctx.resources.write(hash: hash, mimeType: "image/png", bytes: bytes)
        iconCache[key] = (image, hash)
        return hash
    }
}

private func md5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
