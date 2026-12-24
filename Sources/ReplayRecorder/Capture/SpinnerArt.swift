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

enum SpinnerArt {

    @MainActor
    static func png(diameter: CGFloat, color: UIColor, phase: Int = 0) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let size = CGSize(width: diameter, height: diameter)
        let ticks = 12
        let tickWidth = diameter * 0.09
        let tickLength = diameter * 0.28
        let innerRadius = diameter * 0.20

        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            for i in 0..<ticks {
                let alpha = 0.25 + 0.75 * CGFloat(i) / CGFloat(ticks - 1)
                cg.saveGState()
                cg.translateBy(x: diameter / 2, y: diameter / 2)
                cg.rotate(by: CGFloat(i + phase) / CGFloat(ticks) * 2 * .pi)
                let tick = CGRect(x: -tickWidth / 2, y: innerRadius, width: tickWidth, height: tickLength)
                color.withAlphaComponent(alpha).setFill()
                UIBezierPath(roundedRect: tick, cornerRadius: tickWidth / 2).fill()
                cg.restoreGState()
            }
        }
        return image.pngData()
    }
}
