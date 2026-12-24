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

final class TouchStrokeTracker {

    private let dropStrokeAtDown: (_ x: Double, _ y: Double) -> Bool
    private let onTouch: (_ phase: TouchPhase, _ x: Double, _ y: Double) -> Void

    private var strokeActive = false
    private var lastEmittedX = 0.0
    private var lastEmittedY = 0.0
    private var lastEmittedTime = 0.0

    init(dropStrokeAtDown: @escaping (_ x: Double, _ y: Double) -> Bool = { _, _ in false },
         onTouch: @escaping (_ phase: TouchPhase, _ x: Double, _ y: Double) -> Void) {
        self.dropStrokeAtDown = dropStrokeAtDown
        self.onTouch = onTouch
    }

    func down(x: Double, y: Double, timeMs: Double) {
        strokeActive = !dropStrokeAtDown(x, y)
        if strokeActive { emit(.down, x, y, timeMs) }
    }

    func move(x: Double, y: Double, timeMs: Double) {
        guard strokeActive else { return }
        let traveled = hypot(x - lastEmittedX, y - lastEmittedY)
        if traveled >= Self.minTravelPx || timeMs - lastEmittedTime >= Self.minIntervalMs {
            emit(.move, x, y, timeMs)
        }
    }

    func up(x: Double, y: Double, timeMs: Double) {
        guard strokeActive else { return }
        strokeActive = false
        emit(.up, x, y, timeMs)
    }

    func cancel(x: Double, y: Double, timeMs: Double) {
        up(x: x, y: y, timeMs: timeMs)
    }

    func secondPointerDown() {
        guard strokeActive else { return }
        strokeActive = false
        onTouch(.up, lastEmittedX, lastEmittedY)
    }

    private func emit(_ phase: TouchPhase, _ x: Double, _ y: Double, _ timeMs: Double) {
        lastEmittedX = x
        lastEmittedY = y
        lastEmittedTime = timeMs
        onTouch(phase, x, y)
    }

    private static let minTravelPx = 8.0
    private static let minIntervalMs = 16.0
}
