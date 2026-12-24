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
package final class NotificationLifecycleObserver: NSObject, LifecycleObserver {

    private let center: NotificationCenter
    private var onBackground: (() -> Void)?
    private var onForeground: (() -> Void)?

    public init(center: NotificationCenter = .default) {
        self.center = center
        super.init()
    }

    public func start(onBackground: @escaping () -> Void, onForeground: @escaping () -> Void) {
        stop()
        self.onBackground = onBackground
        self.onForeground = onForeground
        center.addObserver(self, selector: #selector(handleBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(handleForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    public func stop() {
        center.removeObserver(self)
        onBackground = nil
        onForeground = nil
    }

    @objc private func handleBackground() { onBackground?() }
    @objc private func handleForeground() { onForeground?() }
}
