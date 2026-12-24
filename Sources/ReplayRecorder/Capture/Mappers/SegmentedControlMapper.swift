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

final class SegmentedControlMapper: WireframeMapper {
    let viewType: UIView.Type = UISegmentedControl.self
    var stopsTraversal: Bool { true }

    private static let platterInset: Double = 2

    private let spriteColors = SpriteColorCache()

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let seg = view as? UISegmentedControl, seg.numberOfSegments > 0 else { return [] }
        var out: [Wireframe] = []
        if let background = BackgroundShape.of(view, ctx, slot: WireframeIds.background) {
            out.append(.shape(background))
        }

        let masked = ctx.isTextMasked(.input)
        let radius = Double(seg.layer.cornerRadius)
        let sprites = spriteImages(seg)
        out.append(.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.track),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: spriteColors.color(of: sprites.track) ?? fallbackTrack(seg),
            cornerRadius: radius,
            masked: masked ? true : nil
        )))

        let segmentWidth = ctx.width / Double(seg.numberOfSegments)
        let selected = seg.selectedSegmentIndex
        if !masked && selected >= 0 {
            let inset = Self.platterInset
            out.append(.shape(ShapeWireframe(
                id: ctx.id(for: "platter"),
                x: ctx.x + Double(selected) * segmentWidth + inset,
                y: ctx.y + inset,
                width: segmentWidth - 2 * inset, height: ctx.height - 2 * inset,
                backgroundColor: platterColor(seg, sprite: sprites.platter),
                cornerRadius: max(radius - inset, 0)
            )))
        }

        let labelHex = UIColor.label.resolvedColor(with: seg.traitCollection).replayHexRGBA
        for index in 0..<seg.numberOfSegments {
            guard let title = seg.titleForSegment(at: index), !title.isEmpty else { continue }
            out.append(.text(TextWireframe(
                id: ctx.id(for: "label\(index)"),
                x: ctx.x + Double(index) * segmentWidth, y: ctx.y,
                width: segmentWidth, height: ctx.height,
                text: ctx.maskText(title, kind: .option),
                textColor: labelHex,
                textSize: 13,
                textAlign: "center", verticalAlign: "center",
                fontWeight: (!masked && index == selected) ? "bold" : nil,
                masked: ctx.isTextMasked(.option) ? true : nil
            )))
        }
        return out
    }

    private func spriteImages(_ seg: UISegmentedControl) -> (track: UIImage?, platter: UIImage?) {
        var track: UIImage?
        var platter: UIImage?
        func walk(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0 else { return }
            if let imageView = view as? UIImageView, let image = imageView.image,
               image.cgImage != nil, image.size.width > 0 {
                if image.size.width == image.size.height {
                    if platter == nil { platter = image }
                } else if track == nil {
                    track = image
                }
            }
            view.subviews.forEach(walk)
        }
        walk(seg)
        return (track, platter)
    }

    private func platterColor(_ seg: UISegmentedControl, sprite: UIImage?) -> String {
        if let tint = seg.selectedSegmentTintColor {
            return tint.resolvedColor(with: seg.traitCollection).replayHexRGBA
        }
        return spriteColors.color(of: sprite) ?? UIColor.white.replayHexRGBA
    }

    private func fallbackTrack(_ seg: UISegmentedControl) -> String {
        UIColor.tertiarySystemFill.resolvedColor(with: seg.traitCollection).replayHexRGBA
    }
}
