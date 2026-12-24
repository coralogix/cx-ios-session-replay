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

struct SwitchMapper: WireframeMapper {
    let viewType: UIView.Type = UISwitch.self
    var stopsTraversal: Bool { true }

    private static let thumbInset: Double = 2
    private static let glassThumbAspect = 37.0 / 24.0
    private static let glassNeutral = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0x4C / 255)
            : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0x4C / 255)
    }

    private static func isGlass(_ s: UISwitch) -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        let size = s.intrinsicContentSize
        return size.height > 0 && size.width / size.height > 2
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let uiSwitch = view as? UISwitch else { return [] }
        let capsule = ctx.height / 2

        if ctx.isTextMasked(.input) {
            return [.shape(ShapeWireframe(
                id: ctx.id(for: WireframeIds.track),
                x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
                backgroundColor: neutralHex(uiSwitch), cornerRadius: capsule, masked: true
            ))]
        }

        let trackColor = uiSwitch.isOn
            ? hex(uiSwitch.onTintColor ?? .systemGreen, uiSwitch)
            : neutralHex(uiSwitch)
        let track = ShapeWireframe(
            id: ctx.id(for: WireframeIds.track),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            backgroundColor: trackColor, cornerRadius: capsule
        )

        let height = ctx.height - 2 * Self.thumbInset
        let width = Self.isGlass(uiSwitch)
            ? min(height * Self.glassThumbAspect, ctx.width - 2 * Self.thumbInset)
            : height
        let thumb = ShapeWireframe(
            id: ctx.id(for: WireframeIds.thumb),
            x: uiSwitch.isOn ? ctx.x + ctx.width - Self.thumbInset - width : ctx.x + Self.thumbInset,
            y: ctx.y + Self.thumbInset,
            width: width, height: height,
            backgroundColor: hex(.white, uiSwitch),
            cornerRadius: height / 2,
            border: Border(width: 1, color: hex(.secondarySystemFill, uiSwitch))
        )
        return [.shape(track), .shape(thumb)]
    }

    private func neutralHex(_ uiSwitch: UISwitch) -> String {
        hex(Self.isGlass(uiSwitch) ? Self.glassNeutral : .tertiarySystemFill, uiSwitch)
    }

    private func hex(_ color: UIColor, _ view: UIView) -> String {
        color.resolvedColor(with: view.traitCollection).replayHexRGBA
    }
}
