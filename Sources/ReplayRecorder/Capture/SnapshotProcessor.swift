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

final class SnapshotProcessor {

    private let keyframeIntervalMillis: Int
    private var prev: [Wireframe]?
    private var keyframe: [Wireframe] = []
    private var lastKeyframeAt = 0
    private var lastViewport: (Int, Int)?
    private var forceKeyframe = false

    init(keyframeIntervalMillis: Int = 3000) {
        self.keyframeIntervalMillis = keyframeIntervalMillis
    }

    func requestKeyframe() {
        forceKeyframe = true
    }

    var owesKeyframe: Bool { prev == nil || forceKeyframe }

    func process(_ snapshot: Snapshot, now: Int) -> Record? {
        guard snapshot.width >= 1, snapshot.height >= 1 else { return nil }
        let wireframes = snapshot.wireframes
        let viewport = (snapshot.width, snapshot.height)
        let needFull = prev == nil
            || forceKeyframe
            || (lastViewport != nil && viewport != lastViewport!)
            || (now - lastKeyframeAt >= keyframeIntervalMillis
                && !SnapshotDiffer.diff(previous: keyframe, next: wireframes).isEmpty)

        if needFull {
            prev = wireframes
            keyframe = wireframes
            lastKeyframeAt = now
            lastViewport = viewport
            forceKeyframe = false
            return .fullSnapshot(FullSnapshotRecord(
                timestamp: now, width: snapshot.width, height: snapshot.height, wireframes: wireframes))
        }

        let mutation = SnapshotDiffer.diff(previous: prev!, next: wireframes)
        prev = wireframes
        lastViewport = viewport
        if mutation.isEmpty {
            return nil
        }
        return .incremental(IncrementalSnapshotRecord(
            timestamp: now,
            adds: mutation.adds.isEmpty ? nil : mutation.adds,
            removes: mutation.removes.isEmpty ? nil : mutation.removes,
            updates: mutation.updates.isEmpty ? nil : mutation.updates))
    }
}
