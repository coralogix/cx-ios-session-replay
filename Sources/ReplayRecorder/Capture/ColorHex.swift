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

@_spi(Engine) extension UIColor {
    public var replayHexRGBA: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if !getRed(&r, green: &g, blue: &b, alpha: &a) {
            var w: CGFloat = 0, wa: CGFloat = 0
            if getWhite(&w, alpha: &wa) { r = w; g = w; b = w; a = wa }
        }
        func byte(_ c: CGFloat) -> String {
            String(format: "%02X", c.isNaN ? 0 : Int((min(max(c, 0), 1) * 255).rounded()))
        }
        return "#\(byte(r))\(byte(g))\(byte(b))\(byte(a))"
    }
}
