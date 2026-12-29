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
import UIKit
import os.log
@_spi(RumBus) import Coralogix
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

enum Sampling {
    static func sampledIn(_ rate: Int) -> Bool {
        if rate >= 100 { return true }
        if rate <= 0 { return false }
        return Int.random(in: 1...100) <= rate
    }
}

let replayLog = OSLog(subsystem: "CxReplay", category: "CxReplay")

let replaySdkVersion = "0.1.0-alpha.15"

let replayQueueDirectory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ?? FileManager.default.temporaryDirectory).appendingPathComponent("cx-session-replay", isDirectory: true)

struct InstallDeps {
    var sampleRoll: (Int) -> Bool = Sampling.sampledIn
    var warn: (String) -> Void = { os_log("%@", log: replayLog, type: .error, $0) }
    var log: (String) -> Void = { os_log("%@", log: replayLog, type: .info, $0) }
    var windowsProvider: (@MainActor () -> [UIWindow])?
    var screenProvider: (@MainActor () -> CGRect)?
    var transport: (@escaping @Sendable () -> UploadTarget?, @escaping @Sendable () -> Void) -> ReplayTransport = { target, onFatal in
        ReplayBatcher(target: target, session: imageSession, directory: replayQueueDirectory, onFatal: onFatal)
    }
    var clock: () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }
    var frameDriver: @MainActor () -> FrameDriver = { DisplayLinkFrameDriver() }
    var replayEngine: @MainActor () -> ReplayEngine? = { discoverReplayEngine() }
    var encoder: @MainActor () -> ImageEncoder = { .production() }
    var beginBackgroundTask: @MainActor (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier = {
        UIApplication.shared.beginBackgroundTask(withName: "SessionReplayFlush", expirationHandler: $0)
    }
    var endBackgroundTask: @MainActor (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }
    var publish: @Sendable (ReplayToRum) -> Void = { CoralogixRum.publish($0) }
}
