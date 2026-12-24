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

/// Tells the recorder which screen is shown, so that the replay can name screens. Pass it as
/// `RecorderConfig(viewSource:)`. When `start` is called, report the current screen at once and then every change.
/// `stop` may be called without a `start`, and `start` may be called again without a `stop`; the new `report` then
/// replaces the old one. Without a view source, screens are not named.
@MainActor public protocol ReplayViewSource {
    func start(_ report: @escaping @MainActor (String) -> Void)
    func stop()
}

public struct RecorderConfig {
    /// The privacy settings. Everything is masked by default.
    public let privacy: PrivacyConfig
    /// Mappers for your own view types, tried before the built-in ones.
    public let customMappers: [ReplayViewMapper]
    /// Returns the background to draw for a view, or `nil` to let the SDK read it from the view. Default `nil`.
    public let backgroundReader: (@MainActor (UIView) -> ReplayBackground?)?
    /// Returns `true` for a view that is a checkbox, radio button or switch built from other views. Default `nil`: no view
    /// is treated as one.
    public let checkableReader: (@MainActor (UIView) -> Bool)?
    /// The largest image the recorder sends, in bytes. Default 1.5 MB.
    public let maxResourceBytes: Int
    /// Returns `true` when the image with this identifier was already uploaded. By default every image is treated as new.
    public let isResourceKnown: @Sendable (String) -> Bool
    /// Returns the name of a Boolean `@objc` property of `UIView`. Where it is `true`, the view's text and that of its
    /// subviews is masked. It is read on every capture; `nil` or an empty string turns it off.
    public let maskTagName: @MainActor () -> String?
    /// Tells the recorder which screen is shown. Default `nil`: screens are not named.
    public let viewSource: ReplayViewSource?

    public init(
        privacy: PrivacyConfig = PrivacyConfig(),
        customMappers: [ReplayViewMapper] = [],
        backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? = nil,
        checkableReader: (@MainActor (UIView) -> Bool)? = nil,
        maxResourceBytes: Int = 1_572_864,
        isResourceKnown: @escaping @Sendable (String) -> Bool = { _ in false },
        maskTagName: @escaping @MainActor () -> String? = { nil },
        viewSource: ReplayViewSource? = nil
    ) {
        self.privacy = privacy
        self.customMappers = customMappers
        self.backgroundReader = backgroundReader
        self.checkableReader = checkableReader
        self.maxResourceBytes = maxResourceBytes
        self.isResourceKnown = isResourceKnown
        self.maskTagName = maskTagName
        self.viewSource = viewSource
    }
}
