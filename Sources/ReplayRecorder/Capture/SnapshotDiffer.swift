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

struct Mutation: Equatable {
    var adds: [Add]
    var removes: [Int]
    var updates: [Wireframe]

    init(adds: [Add] = [], removes: [Int] = [], updates: [Wireframe] = []) {
        self.adds = adds
        self.removes = removes
        self.updates = updates
    }

    var isEmpty: Bool { adds.isEmpty && removes.isEmpty && updates.isEmpty }
}

enum SnapshotDiffer {

    static func diff(previous: [Wireframe], next: [Wireframe]) -> Mutation {
        let prevById = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nextIds = Set(next.map { $0.id })

        let removes = previous.compactMap { nextIds.contains($0.id) ? nil : $0.id }

        var adds: [Add] = []
        var updates: [Wireframe] = []
        var previousId: Int?
        for wireframe in next {
            if let old = prevById[wireframe.id] {
                if old != wireframe { updates.append(wireframe) }
            } else {
                adds.append(Add(wireframe: wireframe, previousId: previousId))
            }
            previousId = wireframe.id
        }
        return Mutation(adds: adds, removes: removes, updates: updates)
    }
}
