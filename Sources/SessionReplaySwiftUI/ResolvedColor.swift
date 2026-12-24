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

struct ResolvedColor: Hashable {
    var linearRed: Float, linearGreen: Float, linearBlue: Float, opacity: Float

    var red: Float { Self.encode(linearRed) }
    var green: Float { Self.encode(linearGreen) }
    var blue: Float { Self.encode(linearBlue) }

    init(linearRed: Float, linearGreen: Float, linearBlue: Float, opacity: Float) {
        self.linearRed = linearRed; self.linearGreen = linearGreen; self.linearBlue = linearBlue; self.opacity = opacity
    }

    init(colorSpace: Color.RGBColorSpace, red: Float, green: Float, blue: Float, opacity: Float) {
        let lin = colorSpace == .sRGBLinear
        self.init(linearRed: lin ? red : Self.decode(red), linearGreen: lin ? green : Self.decode(green),
                  linearBlue: lin ? blue : Self.decode(blue), opacity: opacity)
    }

    @MainActor static func read(_ value: Any?) -> ResolvedColor? {
        guard let value,
              let r = Reflect.field(value, "linearRed") as? Float, let g = Reflect.field(value, "linearGreen") as? Float,
              let b = Reflect.field(value, "linearBlue") as? Float, let a = Reflect.field(value, "opacity") as? Float
        else { return nil }
        return ResolvedColor(linearRed: r, linearGreen: g, linearBlue: b, opacity: a)
    }

    private static func encode(_ l: Float) -> Float {
        let m = abs(l); let s = m <= 0.0031308 ? m * 12.92 : 1.055 * pow(m, 1 / 2.4) - 0.055
        return l < 0 ? -s : s
    }
    private static func decode(_ v: Float) -> Float {
        let m = abs(v); let l = m <= 0.04045 ? m / 12.92 : pow((m + 0.055) / 1.055, 2.4)
        return v < 0 ? -l : l
    }
}
