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

import Foundation
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

private struct ImagePort: @unchecked Sendable {
    let adapter: RumReplayAdapter
    let recorder: Recorder
}

private let imagePortLock = NSLock()
nonisolated(unsafe) private var imagePort: ImagePort?

extension SessionReplay {
    static func setImagePort(adapter: RumReplayAdapter?, recorder: Recorder?) {
        imagePortLock.withLock { imagePort = adapter.flatMap { a in recorder.map { ImagePort(adapter: a, recorder: $0) } } }
    }

    /// Hands the SDK the pixels of an image drawn outside UIKit. Used by Coralogix cross-platform plugins; a native app
    /// does not need it.
    ///
    /// `reply` is called exactly once. It gets `false` when the image was not accepted: Session Replay is not installed or
    /// not recording, the session is not sampled, `token` or the dimensions are not valid, or the image could not be
    /// prepared. An accepted image is still sent if you stop recording.
    nonisolated public static func emitImage(
        token: String, rgba: Data, pixelWidth: Int, pixelHeight: Int, displayWidth: Double, displayHeight: Double,
        reply: @escaping @Sendable (Bool) -> Void
    ) {
        let (pixels, o1) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        let (expected, o2) = pixels.multipliedReportingOverflow(by: 4)
        guard ImageEncoder.isFlutterToken(token), pixelWidth > 0, pixelHeight > 0, !o1, !o2, rgba.count == expected,
              let port = imagePortLock.withLock({ imagePort }), port.adapter.isRecording()
        else { return reply(false) }
        let small = displayWidth.isFinite && displayHeight.isFinite && displayWidth < 100 && displayHeight < 100
        let submit: @MainActor () -> Void = {
            guard imagePortLock.withLock({ imagePort })?.recorder === port.recorder else { return reply(false) }
            port.recorder.emitImage(token: token, rgba: rgba, width: pixelWidth, height: pixelHeight,
                                    format: small ? .png : .webp, reply: reply)
        }
        DispatchQueue.main.async { MainActor.assumeIsolated(submit) }
    }
}
