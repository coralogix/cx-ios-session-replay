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

import os

enum ReplaySignposts {
    static let log = OSLog(subsystem: "com.coralogix.sessionreplay", category: .pointsOfInterest)
    nonisolated(unsafe) static var observer: (@Sendable (_ name: String, _ begin: Bool) -> Void)?

    static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id)
        observer?("\(name)", true)
        defer {
            os_signpost(.end, log: log, name: name, signpostID: id)
            observer?("\(name)", false)
        }
        return try body()
    }
}
