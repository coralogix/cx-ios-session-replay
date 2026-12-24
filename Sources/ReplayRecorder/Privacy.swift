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

/// How much text is masked, from the least to the most strict. Sensitive inputs, such as passwords, are masked at
/// every level.
public enum TextPrivacy: CaseIterable, Sendable {
    /// Only sensitive inputs are masked.
    case sensitiveInputsOnly
    /// All inputs are masked; other text is shown.
    case maskAllInputs
    /// All text and all inputs are masked. The default.
    case maskAll
}

/// How much of your images is masked, from the least to the most strict.
public enum ImagePrivacy: CaseIterable, Sendable {
    /// Images are recorded as they are.
    case maskNone
    /// Images 100 points or larger on either side are masked; smaller ones, such as icons, are recorded.
    ///
    /// In UIKit, an image with a scale of 1, such as one made with `UIImage(data:)`, is measured in screen pixels: on a 3x
    /// screen it is masked from 300 pixels.
    case maskLargeOnly
    /// Every image is replaced with a solid block, and no image data leaves the device. The default.
    case maskAll
}

/// Whether touches are recorded.
public enum TouchPrivacy: CaseIterable, Sendable {
    case show
    /// Touches are not recorded. The default.
    case hide
}

/// The text, image and touch privacy settings. By default everything is masked and touches are not recorded.
public struct PrivacyConfig: Sendable, Equatable {
    public let text: TextPrivacy
    public let image: ImagePrivacy
    public let touch: TouchPrivacy

    public init(
        text: TextPrivacy = .maskAll,
        image: ImagePrivacy = .maskAll,
        touch: TouchPrivacy = .hide
    ) {
        self.text = text
        self.image = image
        self.touch = touch
    }
}
