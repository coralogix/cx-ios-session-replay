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

/// The content of one externally drawn area at a single moment, used to complete a screenshot. `records` is in the
/// format named by `format` and is sent as is. `readTimeMillis` is the time the content was read; a snapshot read
/// too long before or after the screenshot is left out.
public struct SlotSnapshot {
    let format: String
    let records: [JSONValue]
    let readTimeMillis: Int
    var nestedSlotIds: [String] = []

    package init(format: String, records: [JSONValue], readTimeMillis: Int, nestedSlotIds: [String] = []) {
        self.format = format; self.records = records; self.readTimeMillis = readTimeMillis; self.nestedSlotIds = nestedSlotIds
    }
}

extension SlotSnapshot {
    /// Creates a snapshot from JSON text. Returns `nil` unless `recordsJSON` is a JSON array; its elements become the
    /// records.
    public init?(format: String, recordsJSON: String, readTimeMillis: Int, nestedSlotIds: [String] = []) {
        guard case .array(let records)? = try? JSONValue(parsing: recordsJSON) else { return nil }
        self.init(
            format: format, records: records, readTimeMillis: readTimeMillis, nestedSlotIds: nestedSlotIds)
    }
}

/// Supplies the content of externally drawn areas when a screenshot is taken. Answer `completion` with the content of
/// the area `slotId`, or with `nil` when you don't have it; the area is then drawn as a placeholder box. Both the call
/// and the completion are on the main thread.
@MainActor
public protocol SlotSnapshotSource: AnyObject, Sendable {
    func snapshot(slotId: String, completion: @escaping (SlotSnapshot?) -> Void)
}
