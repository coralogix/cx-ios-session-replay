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
import CryptoKit

final class RefreshControlMapper: WireframeMapper {
    let viewType: UIView.Type = UIRefreshControl.self
    var stopsTraversal: Bool { true }

    private static let diameter: Double = 24

    private var cachedHashes: [Int: String] = [:]

    nonisolated(unsafe) private let clock: () -> Int

    nonisolated init(clock: @escaping () -> Int = { Int(ProcessInfo.processInfo.systemUptime * 1000) }) {
        self.clock = clock
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        let diameter = Self.diameter
        let x = ctx.x + (ctx.width - diameter) / 2
        let y = ctx.y + (ctx.height - diameter) / 2
        if ctx.maskImage(isLarge: false) {
            return [.image(ImageWireframe(
                id: ctx.id(for: WireframeIds.content),
                x: x, y: y, width: diameter, height: diameter,
                masked: true
            ))]
        }
        guard let hash = spinnerHash(view, ctx) else { return [] }
        return [.image(ImageWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: x, y: y, width: diameter, height: diameter,
            resourceId: hash,
            mimeType: "image/png",
            scaleType: "contain"
        ))]
    }

    private func spinnerHash(_ view: UIView, _ ctx: MapperContext) -> String? {
        let refreshing = (view as? UIRefreshControl)?.isRefreshing == true
        let phase = refreshing ? ((clock() / 250) % 4) * 3 : 0
        if let hit = cachedHashes[phase] { return hit }
        let gray = UIColor.systemGray.resolvedColor(with: view.traitCollection)
        guard let bytes = SpinnerArt.png(diameter: Self.diameter, color: gray, phase: phase) else { return nil }
        let hash = md5Hex(bytes)
        ctx.resources.write(hash: hash, mimeType: "image/png", bytes: bytes)
        cachedHashes[phase] = hash
        return hash
    }
}

private func md5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
