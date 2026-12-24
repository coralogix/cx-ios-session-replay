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
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

struct ReplayEnvelope: Codable, Equatable {
    let sessionId: String
    let os: String
    let framework: String
    var subFramework: String?
    var screenshotId: String?
    let records: [Record]
    var sessionCreationTime: Int = 0
    var serials: [Int]?

    private enum CodingKeys: String, CodingKey { case sessionId, os, framework, subFramework, screenshotId, records }

    init(sessionId: String, framework: String, records: [Record],
         subFramework: String? = nil, screenshotId: String? = nil, os: String = "ios", sessionCreationTime: Int = 0,
         serials: [Int]? = nil) {
        self.sessionId = sessionId
        self.os = os
        self.framework = framework
        self.records = records
        self.subFramework = subFramework
        self.screenshotId = screenshotId
        self.sessionCreationTime = sessionCreationTime
        self.serials = serials
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stamped = try c.decode([Stamped].self, forKey: .records)
        let serials = stamped.compactMap(\.serial)
        self.init(sessionId: try c.decode(String.self, forKey: .sessionId),
                  framework: try c.decode(String.self, forKey: .framework), records: stamped.map(\.record),
                  subFramework: try c.decodeIfPresent(String.self, forKey: .subFramework),
                  screenshotId: try c.decodeIfPresent(String.self, forKey: .screenshotId),
                  os: try c.decode(String.self, forKey: .os),
                  serials: serials.count == stamped.count && !stamped.isEmpty ? serials : nil)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(os, forKey: .os)
        try c.encode(framework, forKey: .framework)
        try c.encodeIfPresent(subFramework, forKey: .subFramework)
        try c.encodeIfPresent(screenshotId, forKey: .screenshotId)
        var list = c.nestedUnkeyedContainer(forKey: .records)
        for (i, record) in records.enumerated() { try list.encode(Stamped(record: record, serial: serials?[i])) }
    }

    private struct Stamped: Codable {
        let record: Record
        let serial: Int?
        private enum Key: String, CodingKey { case serial }
        init(record: Record, serial: Int?) { self.record = record; self.serial = serial }
        init(from decoder: Decoder) throws {
            record = try Record(from: decoder)
            serial = try decoder.container(keyedBy: Key.self).decodeIfPresent(Int.self, forKey: .serial)
        }
        func encode(to encoder: Encoder) throws {
            try record.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self)
            try c.encodeIfPresent(serial, forKey: .serial)
        }
    }
}

extension SnapshotBuilder {
    @MainActor
    static func envelope(
        window: UIView,
        sessionId: String,
        timestamp: Int,
        screenshotId: String? = nil,
        resources: ResourceSink = NoOpResourceSink(),
        framework: String = "ios",
        subFramework: String? = nil
    ) -> ReplayEnvelope {
        ReplayEnvelope(
            sessionId: sessionId, framework: framework,
            records: [.fullSnapshot(keyframe(window: window, timestamp: timestamp, resources: resources))],
            subFramework: subFramework, screenshotId: screenshotId)
    }

    @MainActor
    static func envelope(
        windows: [UIWindow],
        screen: CGRect,
        sessionId: String,
        timestamp: Int,
        screenshotId: String? = nil,
        resources: ResourceSink = NoOpResourceSink(),
        framework: String = "ios",
        subFramework: String? = nil
    ) -> ReplayEnvelope {
        ReplayEnvelope(
            sessionId: sessionId, framework: framework,
            records: [.fullSnapshot(keyframe(windows: windows, screen: screen, timestamp: timestamp, resources: resources))],
            subFramework: subFramework, screenshotId: screenshotId)
    }
}
