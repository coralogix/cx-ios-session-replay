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

@MainActor
final class SpriteColorCache {

    private var cache: [ObjectIdentifier: (image: UIImage, color: String?)] = [:]

    func color(of image: UIImage?) -> String? {
        guard let image else { return nil }
        let key = ObjectIdentifier(image)
        if let hit = cache[key] { return hit.color }
        let color = Self.centerPixelHex(image)
        cache[key] = (image, color)
        return color
    }

    private static func centerPixelHex(_ image: UIImage) -> String? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(cg, in: CGRect(
            x: -CGFloat(cg.width) / 2 + 0.5, y: -CGFloat(cg.height) / 2 + 0.5,
            width: CGFloat(cg.width), height: CGFloat(cg.height)
        ))
        let alpha = CGFloat(pixel[3])
        guard alpha > 0 else { return nil }
        return UIColor(
            red: min(1, CGFloat(pixel[0]) / alpha),
            green: min(1, CGFloat(pixel[1]) / alpha),
            blue: min(1, CGFloat(pixel[2]) / alpha),
            alpha: alpha / 255
        ).replayHexRGBA
    }
}
