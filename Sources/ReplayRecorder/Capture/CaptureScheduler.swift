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

final class CaptureScheduler {

    private let windowMillis: Int
    private let clock: () -> Int
    private let onCapture: () -> Void
    private var lastCaptureAt: Int?

    init(windowMillis: Int = 64, clock: @escaping () -> Int, onCapture: @escaping () -> Void) {
        self.windowMillis = windowMillis
        self.clock = clock
        self.onCapture = onCapture
    }

    func onTick() {
        let now = clock()
        if let last = lastCaptureAt, now - last < windowMillis { return }
        lastCaptureAt = now
        onCapture()
    }
}
