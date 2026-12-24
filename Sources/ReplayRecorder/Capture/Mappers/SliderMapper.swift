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

final class SliderMapper: WireframeMapper {
    let viewType: UIView.Type = UISlider.self
    var stopsTraversal: Bool { true }

    private let spriteColors = SpriteColorCache()

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let slider = view as? UISlider else { return [] }
        var out: [Wireframe] = []
        if let background = BackgroundShape.of(view, ctx, slot: WireframeIds.background) {
            out.append(.shape(background))
        }

        let trackRect = slider.trackRect(forBounds: slider.bounds)
        let radius = Double(trackRect.height) / 2
        let track = ShapeWireframe(
            id: ctx.id(for: WireframeIds.track),
            x: ctx.x + Double(trackRect.minX), y: ctx.y + Double(trackRect.minY),
            width: Double(trackRect.width), height: Double(trackRect.height),
            backgroundColor: trackColor(slider, trackRect: trackRect),
            cornerRadius: radius,
            masked: ctx.isTextMasked(.input) ? true : nil
        )
        out.append(.shape(track))

        if ctx.isTextMasked(.input) { return out }

        let span = Double(slider.maximumValue) - Double(slider.minimumValue)
        let raw = span > 0 ? (Double(slider.value) - Double(slider.minimumValue)) / span : 0
        let fraction = (min(max(raw, 0), 1) * 1e6).rounded() / 1e6
        if fraction > 0 {
            out.append(.shape(ShapeWireframe(
                id: ctx.id(for: WireframeIds.content),
                x: track.x, y: track.y,
                width: track.width * fraction, height: track.height,
                backgroundColor: fillColor(slider),
                cornerRadius: radius
            )))
        }

        let thumbRect = slider.thumbRect(forBounds: slider.bounds, trackRect: trackRect, value: slider.value)
        out.append(.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.thumb),
            x: ctx.x + Double(thumbRect.minX), y: ctx.y + Double(thumbRect.minY),
            width: Double(thumbRect.width), height: Double(thumbRect.height),
            backgroundColor: hex(slider.thumbTintColor ?? .white, slider),
            cornerRadius: Double(thumbRect.height) / 2,
            border: Border(width: 1, color: hex(.secondarySystemFill, slider))
        )))
        return out
    }

    private func fillColor(_ slider: UISlider) -> String {
        hex(slider.minimumTrackTintColor ?? slider.tintColor ?? .systemBlue, slider)
    }

    private func trackColor(_ slider: UISlider, trackRect: CGRect) -> String {
        if let hex = spriteColors.color(of: trackSprite(slider)) { return hex }
        if let hex = structuralTrackColor(slider, trackRect: trackRect) { return hex }
        return hex(.secondarySystemFill, slider)
    }

    private func trackSprite(_ slider: UISlider) -> UIImage? {
        var found: UIImage?
        func walk(_ view: UIView) {
            guard found == nil, !view.isHidden, view.alpha > 0 else { return }
            if let imageView = view as? UIImageView, let image = imageView.image,
               image.renderingMode != .alwaysTemplate, image.cgImage != nil,
               image.size.height > 0, image.size.height <= 8 {
                found = image
                return
            }
            view.subviews.forEach(walk)
        }
        walk(slider)
        return found
    }

    private func structuralTrackColor(_ slider: UISlider, trackRect: CGRect) -> String? {
        var found: String?
        func walk(_ view: UIView) {
            guard found == nil, !view.isHidden, view.alpha > 0 else { return }
            if !(view is UIImageView), let bg = view.backgroundColor,
               abs(view.bounds.width - trackRect.width) <= 1,
               abs(view.bounds.height - trackRect.height) <= 1 {
                found = bg.replayHexRGBA
                return
            }
            view.subviews.forEach(walk)
        }
        walk(slider)
        return found
    }

    private func hex(_ color: UIColor, _ view: UIView) -> String {
        color.resolvedColor(with: view.traitCollection).replayHexRGBA
    }
}
