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

extension UIView {
    @MainActor
    var replayIsUnderVibrancy: Bool {
        var ancestor = superview
        while let current = ancestor {
            if let effectView = current as? UIVisualEffectView, effectView.effect is UIVibrancyEffect {
                return true
            }
            ancestor = current.superview
        }
        return false
    }
}

extension UIColor {
    var replayIsNearWhite: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
        return r >= 0.95 && g >= 0.95 && b >= 0.95
    }
}
