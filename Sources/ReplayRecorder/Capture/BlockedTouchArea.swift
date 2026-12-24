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

enum BlockedTouchArea {

    @MainActor
    static func contains(in window: UIWindow, screenX: Double, screenY: Double, rects: ReplayBlockedRects?) -> Bool {
        let origin = window.frame.origin
        let local = CGPoint(x: screenX - Double(origin.x), y: screenY - Double(origin.y))
        for subview in window.subviews where scan(subview, point: local, in: window, rects: rects) { return true }
        return false
    }

    @MainActor
    private static func scan(_ view: UIView, point: CGPoint, in window: UIWindow, rects: ReplayBlockedRects?) -> Bool {
        guard !view.isHidden else { return false }
        if view.convert(view.bounds, to: window).contains(point),
           view.replayBlocked || rects?.suppresses(view, localPoint: window.convert(point, to: view)) == true {
            return true
        }
        for subview in view.subviews where scan(subview, point: point, in: window, rects: rects) { return true }
        return false
    }
}
