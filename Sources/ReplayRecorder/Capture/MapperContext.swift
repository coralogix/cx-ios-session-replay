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
import CryptoKit

@_spi(Engine) public enum TextKind {
    case `static`
    case input
    case sensitiveInput
    case option
}

extension TextKind {
    private var maskSeverity: Int {
        switch self {
        case .static: return 0
        case .input, .option: return 1
        case .sensitiveInput: return 2
        }
    }

    @_spi(Engine) public static func stricter(_ a: TextKind?, _ b: TextKind?) -> TextKind? {
        switch (a, b) {
        case let (a?, b?): return a.maskSeverity >= b.maskSeverity ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

protocol ContentMasker {
    func maskText(_ text: String, kind: TextKind) -> String
    func isTextMasked(kind: TextKind) -> Bool
    func maskImage(isLarge: Bool) -> Bool

    func overriding(text: TextPrivacy?, image: ImagePrivacy?) -> ContentMasker

    func tighteningTextKind(toAtLeast floor: TextKind?) -> ContentMasker

    func lockingTextAtMaskAll() -> ContentMasker
}

extension ContentMasker {
    func overriding(text: TextPrivacy?, image: ImagePrivacy?) -> ContentMasker { self }

    func tighteningTextKind(toAtLeast floor: TextKind?) -> ContentMasker { self }

    func lockingTextAtMaskAll() -> ContentMasker { self }
}

struct NoOpMasker: ContentMasker {
    func maskText(_ text: String, kind: TextKind) -> String { text }
    func isTextMasked(kind: TextKind) -> Bool { false }
    func maskImage(isLarge: Bool) -> Bool { false }
}

@_spi(Engine) public protocol ResourceSink {
    func write(hash: String, mimeType: String, bytes: Data)
}

@_spi(Engine) extension ResourceSink {
    public func writePNG(_ bytes: Data) -> String {
        let hash = Insecure.MD5.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        write(hash: hash, mimeType: "image/png", bytes: bytes)
        return hash
    }
}

package struct NoOpResourceSink: ResourceSink {
    public init() {}
    public func write(hash: String, mimeType: String, bytes: Data) {}
}

@_spi(Engine) @MainActor
public final class MapperContext {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let resources: ResourceSink
    public let encoder: ImageEncoder
    public let blockedRects: ReplayBlockedRects
    package let maskTagName: String?

    private let masker: ContentMasker
    private let resolveId: (String) -> Int
    let backgroundReader: (@MainActor (UIView) -> ReplayBackground?)?

    init(
        x: Double, y: Double, width: Double, height: Double,
        masker: ContentMasker, resources: ResourceSink, resolveId: @escaping (String) -> Int,
        backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? = nil,
        encoder: ImageEncoder = .inline(),
        blockedRects: ReplayBlockedRects = ReplayBlockedRects(),
        maskTagName: String? = nil
    ) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.masker = masker
        self.resources = resources
        self.resolveId = resolveId
        self.backgroundReader = backgroundReader
        self.encoder = encoder
        self.blockedRects = blockedRects
        self.maskTagName = maskTagName
    }

    public func id(for slot: String) -> Int { resolveId(slot) }

    public func maskText(_ text: String, kind: TextKind) -> String { masker.maskText(text, kind: kind) }
    public func isTextMasked(_ kind: TextKind) -> Bool { masker.isTextMasked(kind: kind) }
    public func maskImage(isLarge: Bool) -> Bool { masker.maskImage(isLarge: isLarge) }

    public func overriding(text: TextPrivacy?, image: ImagePrivacy?) -> MapperContext {
        child(masker.overriding(text: text, image: image))
    }

    public func tightening(kind floor: TextKind?) -> MapperContext {
        child(masker.tighteningTextKind(toAtLeast: floor))
    }

    private func child(_ masker: ContentMasker) -> MapperContext {
        MapperContext(x: x, y: y, width: width, height: height, masker: masker, resources: resources,
                      resolveId: resolveId, encoder: encoder, blockedRects: blockedRects, maskTagName: maskTagName)
    }

    public static let blockedLabel = "Blocked"
}
