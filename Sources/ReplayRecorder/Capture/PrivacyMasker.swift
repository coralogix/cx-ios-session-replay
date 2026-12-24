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

struct PrivacyMasker: ContentMasker {
    private let textLevel: TextPrivacy
    private let imageLevel: ImagePrivacy
    private let kindFloor: TextKind?
    private let textLocked: Bool

    init(privacy: PrivacyConfig) {
        self.textLevel = privacy.text
        self.imageLevel = privacy.image
        self.kindFloor = nil
        self.textLocked = false
    }

    private init(text: TextPrivacy, image: ImagePrivacy, kindFloor: TextKind?, textLocked: Bool) {
        self.textLevel = textLocked ? .maskAll : text
        self.imageLevel = image
        self.kindFloor = kindFloor
        self.textLocked = textLocked
    }

    func overriding(text: TextPrivacy?, image: ImagePrivacy?) -> ContentMasker {
        PrivacyMasker(text: text ?? textLevel, image: image ?? imageLevel, kindFloor: kindFloor, textLocked: textLocked)
    }

    func lockingTextAtMaskAll() -> ContentMasker {
        PrivacyMasker(text: .maskAll, image: imageLevel, kindFloor: kindFloor, textLocked: true)
    }

    func tighteningTextKind(toAtLeast floor: TextKind?) -> ContentMasker {
        PrivacyMasker(text: textLevel, image: imageLevel, kindFloor: TextKind.stricter(kindFloor, floor), textLocked: textLocked)
    }

    func maskText(_ text: String, kind: TextKind) -> String {
        switch obfuscator(for: floored(kind)) {
        case .reveal: return text
        case .spacePreserving: return Self.spacePreservingMask(text)
        case .fixLength: return Self.fixLengthMask
        }
    }

    func isTextMasked(kind: TextKind) -> Bool {
        obfuscator(for: floored(kind)) != .reveal
    }

    private func floored(_ kind: TextKind) -> TextKind {
        TextKind.stricter(kind, kindFloor) ?? kind
    }

    func maskImage(isLarge: Bool) -> Bool {
        switch imageLevel {
        case .maskNone: return false
        case .maskLargeOnly: return isLarge
        case .maskAll: return true
        }
    }

    private enum Obfuscator { case reveal, spacePreserving, fixLength }

    private func obfuscator(for kind: TextKind) -> Obfuscator {
        switch kind {
        case .static:
            return textLevel == .maskAll ? .spacePreserving : .reveal
        case .input, .option:
            return textLevel == .sensitiveInputsOnly ? .reveal : .fixLength
        case .sensitiveInput:
            return .fixLength
        }
    }

    private static let fixLengthMask = "***"

    private static func spacePreservingMask(_ text: String) -> String {
        var masked = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case " ", "\n", "\r", "\t": masked.unicodeScalars.append(scalar)
            default: masked.unicodeScalars.append("x")
            }
        }
        return masked
    }
}
