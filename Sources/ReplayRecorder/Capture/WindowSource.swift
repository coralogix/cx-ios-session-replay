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

package enum WindowSource {

    @MainActor
    public static func current() -> [UIWindow] {
        activeWindowScene()?.windows ?? []
    }

    @MainActor
    public static func screenBounds() -> CGRect {
        activeWindowScene()?.screen.bounds ?? .zero
    }

    static let keyboardWindowClassNames: Set<String> = [
        "UITextEffectsWindow",
        "UIRemoteKeyboardWindow",
    ]

    @MainActor
    static func capturesTouches(
        in window: UIWindow,
        skippingClasses: Set<String> = keyboardWindowClassNames
    ) -> Bool {
        !skippingClasses.contains(className(type(of: window)))
    }

    @MainActor
    private static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}
