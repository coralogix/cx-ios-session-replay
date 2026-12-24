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

/// The background of one view, as returned by `backgroundReader`. When you return one, it replaces the view's own
/// background color and layer border. A border side is drawn when its width is above 0 and its color is visible. A
/// list that does not have 4 entries is ignored, and radii that are missing or all 0 keep the view's own corners.
public struct ReplayBackground: Equatable {
    public let color: UIColor?
    public let cornerRadii: [Double]?
    public let borderWidths: [Double]?
    public let borderColors: [UIColor]?

    public init(
        color: UIColor? = nil,
        cornerRadii: [Double]? = nil,
        borderWidths: [Double]? = nil,
        borderColors: [UIColor]? = nil
    ) {
        self.color = color
        self.cornerRadii = cornerRadii
        self.borderWidths = borderWidths
        self.borderColors = borderColors
    }
}
