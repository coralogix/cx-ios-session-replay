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
@_spi(Plugin) import ReplayRecorder

/// The settings of Session Replay, passed to `SessionReplay.install(config:)`.
public struct SessionReplayConfig {
    /// The capture and masking settings.
    public let recorder: RecorderConfig

    /// The privacy settings. Everything is masked by default.
    public var privacy: PrivacyConfig { recorder.privacy }

    /// The percentage, from 0 to 100, of the sessions sampled by RUM that are also recorded. Default 100. With a RUM
    /// `sessionSampleRate` of 50 and a `sampleRate` of 50, one session in four is recorded. It is decided once per
    /// session. A session that RUM did not keep when it started is not recorded.
    public let sampleRate: Int

    /// Whether recording starts by itself after `install`. Default `true`. With `false`, call `startRecording()`.
    public let startRecordingImmediately: Bool

    /// Mappers for your own view types, tried before the built-in ones. Empty by default.
    public var customMappers: [ReplayViewMapper] { recorder.customMappers }

    /// The platform name sent with the recording. Default `"ios"`; a cross-platform plugin sets its own.
    public let framework: String

    /// A second platform name sent with the recording, for cross-platform plugins. Default `nil`.
    public let subFramework: String?

    /// Returns the background to draw for a view, or `nil` to let the SDK read it from the view. When it returns one, its
    /// fill, corner radii and borders replace the view's own. Use it for views that draw their own borders, as React
    /// Native does. Default `nil`.
    public var backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? { recorder.backgroundReader }

    /// Returns `true` for a view that is a checkbox, radio button or switch built from other views. When such a control's
    /// input text is masked, what shows its state is replaced with a plain outline. Default `nil`: no view is treated as
    /// one.
    public var checkableReader: (@MainActor (UIView) -> Bool)? { recorder.checkableReader }

    public init(
        privacy: PrivacyConfig = PrivacyConfig(),
        sampleRate: Int = 100,
        startRecordingImmediately: Bool = true,
        customMappers: [ReplayViewMapper] = [],
        framework: String = "ios",
        subFramework: String? = nil,
        backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? = nil,
        checkableReader: (@MainActor (UIView) -> Bool)? = nil
    ) {
        self.recorder = RecorderConfig(privacy: privacy, customMappers: customMappers,
                                       backgroundReader: backgroundReader, checkableReader: checkableReader)
        self.sampleRate = min(max(sampleRate, 0), 100)
        self.startRecordingImmediately = startRecordingImmediately
        self.framework = framework
        self.subFramework = subFramework
    }
}
