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

import SwiftUI
import UIKit
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

@available(iOS 15, *)
extension DisplayListWalk {

    func text(_ leaf: TextLeaf, box: CGRect, local: CGAffineTransform, slot: String, _ ctx: MapperContext) -> [Wireframe] {
        let storage = leaf.storage
        let memory = TextMemory.of(host)
        let last = memory.last[slot].flatMap { $0.leaf.storage === storage ? $0 : nil }
        let style = last?.style ?? Self.style(storage, host.traitCollection)
        let string = style.string
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let font = style.font
        let scale = (x: hypot(local.a, local.b), y: hypot(local.c, local.d))
        let size = leaf.size ?? CGSize(width: box.width / scale.x, height: box.height / scale.y)
        let laid = CGRect(x: box.midX - size.width * scale.x / 2, y: box.midY - size.height * scale.y / 2,
                          width: size.width * scale.x, height: size.height * scale.y)
        if Self.isRedactionPlaceholder(string) {
            return Self.redactionBars(laid, font ?? .systemFont(ofSize: 17), scale.y, color: style.color, slot: slot, ctx)
        }
        let cut = last.flatMap { ($0.leaf.size ?? $0.box.size) == (leaf.size ?? box.size) ? $0.cut : nil }
            ?? Self.truncation(storage, leaf.layout, size, lineHeight: font?.lineHeight ?? 20)
        memory.current[slot] = TextMemory.Entry(leaf: leaf, box: box, local: local, cut: cut, style: style)

        let shown = ctx.maskText(string, kind: .static)
        return [.text(TextWireframe(
            id: ctx.id(for: slot), x: laid.minX, y: laid.minY, width: laid.width, height: laid.height,
            text: shown,
            textColor: style.color,
            textSize: Double((font?.pointSize ?? 17) * scale.y),
            textAlign: style.align,
            verticalAlign: "top",
            fontWeight: style.weight,
            italic: style.italic,
            textDecoration: style.decoration,
            truncationMode: shown.unicodeScalars.count == string.unicodeScalars.count ? cut.mode : nil,
            lineHeight: Self.lineHeight(storage, font, scale.y, leaf.layout),
            masked: ctx.isTextMasked(.static) ? true : nil))]
    }

    private static func lineHeight(_ storage: NSAttributedString, _ font: UIFont?, _ scaleY: CGFloat,
                                   _ layout: Any?) -> Double? {
        var spaced = false
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let style = value as? NSParagraphStyle, style.lineSpacing > 0 { spaced = true }
        }
        guard !spaced, let font, Reflect.field(layout, "minScaleFactor") as? CGFloat ?? 1 >= 1 else { return nil }
        let height = Double(font.lineHeight * scaleY)
        return height.isFinite && height > 0 ? height : nil
    }

    static func isRedactionPlaceholder(_ string: String) -> Bool {
        let scalars = string.unicodeScalars
        return scalars.contains { !$0.properties.isWhitespace }
            && scalars.allSatisfy { $0.properties.isWhitespace || (0x10_0000...0x10_FFFD).contains($0.value) }
    }

    private static func redactionBars(_ laid: CGRect, _ font: UIFont, _ k: CGFloat, color: String, slot: String,
                                      _ ctx: MapperContext) -> [Wireframe] {
        let line = font.lineHeight * k, cap = font.capHeight * k
        return (0..<max(1, Int((laid.height / line).rounded()))).map { i in
            .shape(ShapeWireframe(id: ctx.id(for: i == 0 ? slot : "\(slot):bar\(i)"), x: laid.minX,
                                  y: laid.minY + CGFloat(i) * line + font.ascender * k - cap, width: laid.width, height: cap,
                                  backgroundColor: color, cornerRadius: Double(cap / 10)))
        }
    }

    func lastText(_ slot: String, _ ctx: MapperContext) -> [Wireframe] {
        guard let last = TextMemory.of(host).last[slot] else { return [] }
        return text(last.leaf, box: last.box, local: last.local, slot: slot, ctx)
    }

    private static func style(_ storage: NSAttributedString, _ traits: UITraitCollection) -> TextMemory.Style {
        let run = dominantRun(storage)
        let font = run[.font] as? UIFont
        return TextMemory.Style(
            string: storage.string.replacingOccurrences(of: "\u{FFFC}", with: ""), font: font,
            color: (run[.foregroundColor] as? UIColor ?? .label).resolvedColor(with: traits).replayHexRGBA,
            align: ((run[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .natural).replayTextAlign,
            weight: font?.replayFontWeight, italic: font?.replayItalic, decoration: decoration(run))
    }

    private static func dominantRun(_ storage: NSAttributedString) -> [NSAttributedString.Key: Any] {
        var best: [NSAttributedString.Key: Any] = [:]
        var longest = 0
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            if range.length > longest, attributes[.attachment] == nil { best = attributes; longest = range.length }
        }
        return best
    }

    private static func decoration(_ style: [NSAttributedString.Key: Any]) -> String? {
        if style[.strikethroughStyle] as? Int ?? 0 != 0 { return "line-through" }
        if style[.underlineStyle] as? Int ?? 0 != 0 { return "underline" }
        return nil
    }

    private static func truncation(_ storage: NSAttributedString, _ layout: Any?, _ frame: CGSize,
                                   lineHeight: CGFloat) -> TextMemory.Cut {
        TextMemory.measures += 1
        guard Reflect.field(layout, "minScaleFactor") as? CGFloat ?? 1 >= 1 else { return TextMemory.Cut(mode: nil) }
        let oneLine = Reflect.field(layout, "lineLimit") as? Int == 1
        let wrapping = NSMutableAttributedString(attributedString: storage)
        wrapping.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: NSRange(location: 0, length: wrapping.length))
        let bound = CGSize(width: oneLine ? .greatestFiniteMagnitude : frame.width + 1, height: .greatestFiniteMagnitude)
        let needed = wrapping.boundingRect(with: bound, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        guard needed.width > frame.width + 1 || needed.height > frame.height + lineHeight / 2 else { return TextMemory.Cut(mode: nil) }
        switch Reflect.field(layout, "truncationMode") as? Text.TruncationMode {
        case .head?: return TextMemory.Cut(mode: "head")
        case .middle?: return TextMemory.Cut(mode: "middle")
        default: return TextMemory.Cut(mode: "tail")
        }
    }
}

@available(iOS 15, *)
@MainActor
struct TextLeaf {
    let storage: NSAttributedString
    let layout: Any?
    let size: CGSize?

    init?(_ payload: Any?) {
        let first = Reflect.index(payload, 0)
        let drawing = Reflect.field(first, "text") ?? first
        guard let storage = Reflect.field(drawing, "storage") as? NSAttributedString else { return nil }
        self.storage = storage
        layout = Reflect.field(drawing, "layoutProperties")
        size = Reflect.index(payload, 1) as? CGSize
    }
}

@available(iOS 15, *)
@MainActor
final class TextMemory {
    struct Entry { let leaf: TextLeaf; let box: CGRect; let local: CGAffineTransform; let cut: Cut; let style: Style }
    struct Style {
        let string: String
        let font: UIFont?
        let color: String
        let align: String
        let weight: String?
        let italic: Bool?
        let decoration: String?
    }
    struct Cut { let mode: String? }
    private(set) var last: [String: Entry] = [:]
    var current: [String: Entry] = [:]
    static var measures = 0

    func rotate() { last = current; current = [:] }

    private nonisolated(unsafe) static let key = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    static func of(_ host: UIView) -> TextMemory {
        if let hit = objc_getAssociatedObject(host, key) as? TextMemory { return hit }
        let memory = TextMemory()
        objc_setAssociatedObject(host, key, memory, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return memory
    }
}
