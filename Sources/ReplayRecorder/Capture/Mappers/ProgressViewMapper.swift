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

final class ProgressViewMapper: WireframeMapper {
    let viewType: UIView.Type = UIProgressView.self
    var stopsTraversal: Bool { true }

    private let spriteColors = SpriteColorCache()

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let bar = view as? UIProgressView else { return [] }
        var out: [Wireframe] = []
        if let background = BackgroundShape.of(view, ctx, slot: WireframeIds.background) {
            out.append(.shape(background))
        }

        let radius = ctx.height / 2
        let sprites = spriteImages(bar)
        out.append(.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.track),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: spriteColors.color(of: sprites.track) ?? fallbackTrack(bar),
            cornerRadius: radius
        )))

        let fraction = (Double(min(max(bar.progress, 0), 1)) * 1e6).rounded() / 1e6
        if fraction > 0 {
            out.append(.shape(ShapeWireframe(
                id: ctx.id(for: WireframeIds.content),
                x: ctx.x, y: ctx.y, width: ctx.width * fraction, height: ctx.height,
                backgroundColor: spriteColors.color(of: sprites.fill) ?? fallbackFill(bar),
                cornerRadius: radius
            )))
        }
        return out
    }

    private func spriteImages(_ bar: UIProgressView) -> (track: UIImage?, fill: UIImage?) {
        var found: [UIImage] = []
        func walk(_ view: UIView) {
            if let imageView = view as? UIImageView, let image = imageView.image { found.append(image) }
            view.subviews.forEach(walk)
        }
        walk(bar)
        return (found.first, found.count > 1 ? found[1] : nil)
    }

    private func fallbackTrack(_ bar: UIProgressView) -> String {
        (bar.trackTintColor ?? .secondarySystemFill)
            .resolvedColor(with: bar.traitCollection).replayHexRGBA
    }

    private func fallbackFill(_ bar: UIProgressView) -> String {
        (bar.progressTintColor ?? bar.tintColor ?? .systemBlue)
            .resolvedColor(with: bar.traitCollection).replayHexRGBA
    }
}
