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
import ObjectiveC

public enum SlotIds {

    private final class IdBox { let id = UUID().uuidString }

    private nonisolated(unsafe) static let key =
        UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    /// Returns the identifier of `view`, used to match content drawn outside UIKit to its place on screen. The same
    /// view returns the same identifier for as long as it exists.
    public static func of(_ view: UIView) -> String {
        if let box = objc_getAssociatedObject(view, key) as? IdBox { return box.id }
        let box = IdBox()
        objc_setAssociatedObject(view, key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return box.id
    }
}
