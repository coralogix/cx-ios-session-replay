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

@MainActor
package final class NotificationKeyboardObserver: NSObject, KeyboardObserver {

    private let center: NotificationCenter
    private var onKeyboard: ((Bool, Int) -> Void)?

    public init(center: NotificationCenter = .default) {
        self.center = center
        super.init()
    }

    public func start(onKeyboard: @escaping (Bool, Int) -> Void) {
        stop()
        self.onKeyboard = onKeyboard
        center.addObserver(self, selector: #selector(handleShow),
                           name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(handleHide),
                           name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    public func stop() {
        center.removeObserver(self)
        onKeyboard = nil
    }

    @objc private func handleShow(_ note: Notification) {
        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        onKeyboard?(true, Int((end?.height ?? 0).rounded()))
    }

    @objc private func handleHide(_ note: Notification) {
        onKeyboard?(false, 0)
    }
}
