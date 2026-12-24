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
extension DisplayListWalk {

    func map(_ content: DisplayList.Content, box: CGRect, local: CGAffineTransform, slot: String,
             _ ctx: MapperContext) -> [Wireframe] {
        switch content {
        case .color(let color?):
            return [.shape(ShapeWireframe(id: ctx.id(for: slot), x: box.minX, y: box.minY, width: box.width,
                                          height: box.height,
                                          backgroundColor: ColorMatrix.apply(mapping.filters, to: color).replayHex))]
        case .shape(let path?, let paint, let fit, let eoFill):
            return shape(path, paint, fit, eoFill: eoFill, local: local, slot: slot, ctx).map { [$0] } ?? []
        case .text(let leaf?):
            return text(leaf, box: box, local: local, slot: slot, ctx)
        case .interpolated:
            return lastText(slot, ctx)
        case .image(let bitmap?):
            return image(bitmap, box, slot, ctx) ?? [placeholder("image", box, slot, ctx)]
        case .drawing(let drawing?):
            return self.drawing(drawing, box: box, local: local, slot: slot, ctx)
        case .other("backdrop"):
            return [material(box, elevated: false, slot: slot, ctx)]
        case .other(let kind):
            return [placeholder(kind, box, slot, ctx)]
        case .color(nil), .shape(nil, _, _, _), .text(nil), .platformView, .image(nil), .drawing(nil):
            return [placeholder(content.kind, box, slot, ctx)]
        }
    }

    func placeholder(_ label: String, _ box: CGRect, _ slot: String, _ ctx: MapperContext) -> Wireframe {
        .placeholder(PlaceholderWireframe(id: ctx.id(for: slot), x: box.minX, y: box.minY, width: box.width,
                                          height: box.height, label: label))
    }
}

@available(iOS 15, *)
extension DisplayList.Content {
    var kind: String {
        switch self {
        case .color: "color"
        case .shape: "shape"
        case .text: "text"
        case .interpolated, .drawing: "drawing"
        case .platformView: "platformView"
        case .image: "image"
        case .other(let name): name
        }
    }
}

@available(iOS 15, *)
extension ResolvedColor {
    @MainActor var replayHex: String {
        if let hit = HexMemo.colors[self] { return hit }
        let hex = UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity)).replayHexRGBA
        if HexMemo.colors.count >= 512 { HexMemo.colors.removeAll() }
        HexMemo.colors[self] = hex
        return hex
    }
}

@available(iOS 15, *)
@MainActor private enum HexMemo { static var colors: [ResolvedColor: String] = [:] }
