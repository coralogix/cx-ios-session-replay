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

struct AlertPlatterMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self

    private static let glassPlatterRadius: Double = 34

    func matches(_ view: UIView) -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        return view.next is UIAlertController
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        [.shape(ShapeWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: UIColor.systemBackground
                .resolvedColor(with: view.traitCollection).withAlphaComponent(0.65).replayHexRGBA,
            cornerRadius: min(Self.glassPlatterRadius, min(ctx.width, ctx.height) / 2),
            material: "elevated-blur"
        ))]
    }
}
