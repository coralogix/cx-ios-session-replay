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

struct GeometryStabilizer {
    private let tolerance: CGFloat
    private let adoptAfter: Int
    private var stable: [String: CGRect] = [:]
    private var pending: [String: (rect: CGRect, streak: Int)] = [:]

    init(tolerance: CGFloat = 0.5, adoptAfter: Int = 8) {
        self.tolerance = tolerance
        self.adoptAfter = adoptAfter
    }

    mutating func stabilize(_ key: String, _ observed: CGRect) -> CGRect {
        guard let current = stable[key] else {
            if let candidate = pending[key], approximatelyEqual(candidate.rect, observed) {
                stable[key] = candidate.rect
                pending[key] = nil
                return candidate.rect
            }
            pending[key] = (observed, 1)
            return observed
        }
        if approximatelyEqual(current, observed) {
            pending[key] = nil
            return current
        }
        if let candidate = pending[key], approximatelyEqual(candidate.rect, observed) {
            let streak = candidate.streak + 1
            if streak >= adoptAfter {
                stable[key] = observed
                pending[key] = nil
                return observed
            }
            pending[key] = (candidate.rect, streak)
        } else {
            pending[key] = (observed, 1)
        }
        return current
    }

    private func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
