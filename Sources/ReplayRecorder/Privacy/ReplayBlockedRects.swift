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

@MainActor
@_spi(Engine) @_spi(Plugin) public final class ReplayBlockedRects {
    private final class Entry { var rects: [CGRect]? }

    private let table = NSMapTable<UIView, Entry>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    @_spi(Engine) nonisolated public init() {}

    public func register(_ view: UIView) {
        if table.object(forKey: view) == nil { table.setObject(Entry(), forKey: view) }
    }

    public func push(_ view: UIView, rects: [CGRect]) {
        table.object(forKey: view)?.rects = rects
    }

    func suppresses(_ view: UIView, localPoint: CGPoint) -> Bool {
        guard let entry = table.object(forKey: view) else { return false }
        guard let rects = entry.rects else { return true }
        return rects.contains { $0.contains(localPoint) }
    }

    @_spi(Engine) public func clear() { table.removeAllObjects() }

    @_spi(Engine) public func moveAll(to other: ReplayBlockedRects) {
        for case let view as UIView in table.keyEnumerator().allObjects {
            if let entry = table.object(forKey: view) { other.table.setObject(entry, forKey: view) }
        }
        clear()
    }
}
