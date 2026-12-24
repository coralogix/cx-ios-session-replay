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
import CryptoKit
import CoreText

final class TextMapper: WireframeMapper {
    let viewType: UIView.Type = UILabel.self
    var stopsTraversal: Bool { true }

    func matches(_ view: UIView) -> Bool {
        view is UILabel || view is UITextField || view is UITextView || isRNText(view)
    }

    private static let attributedTextKey = "attributedText"

    private enum RNText { case none, fabric, paper }

    private static var nameVerdicts: [ObjectIdentifier: RNText] = [:]

    private func rnText(_ view: UIView) -> RNText {
        let cls: AnyClass = type(of: view)
        let key = ObjectIdentifier(cls)
        let named: RNText
        if let hit = Self.nameVerdicts[key] {
            named = hit
        } else {
            switch className(cls) {
            case "RCTParagraphComponentView": named = .fabric
            case "RCTTextView":
                named = class_getInstanceVariable(cls, "_textStorage") != nil
                    && class_getInstanceVariable(cls, "_contentFrame") != nil ? .paper : .none
            default: named = .none
            }
            Self.nameVerdicts[key] = named
        }
        if named == .fabric, !view.responds(to: NSSelectorFromString(Self.attributedTextKey)) { return .none }
        return named
    }

    private func isRNText(_ view: UIView) -> Bool { rnText(view) != .none }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        var out: [Wireframe] = []
        out += BackgroundShape.list(view, ctx, slot: WireframeIds.background).map(Wireframe.shape)
        guard let extract = extract(view) else { return out }
        if extract.kind == .static, isIconGlyph(extract.content) {
            if let image = glyph(view, ctx) { out.append(.image(image)) }
        } else if let text = text(view, extract, ctx) {
            out.append(.text(text))
        }
        return out
    }

    private func isIconGlyph(_ content: String) -> Bool {
        let scalars = content.unicodeScalars
        return scalars.count == 1 && scalars.first?.properties.generalCategory == .privateUse
    }

    private struct GlyphKey: Hashable {
        let text: String
        let fontName: String
        let pointSize: CGFloat
        let color: String
        let alignment: Int
        let minimumLineHeight: CGFloat
        let maximumLineHeight: CGFloat
        let baselineOffset: CGFloat
        let width: Double
        let height: Double
        let topAligned: Bool
    }
    private var glyphCache: [GlyphKey: String] = [:]
    private static let glyphCacheLimit = 64

    private func glyph(_ view: UIView, _ ctx: MapperContext) -> ImageWireframe? {
        let box = textBox(view, ctx)
        guard box.width > 0, box.height > 0 else { return nil }
        let id = ctx.id(for: WireframeIds.content)
        if ctx.maskImage(isLarge: false) {
            return ImageWireframe(id: id, x: box.x, y: box.y, width: box.width, height: box.height, masked: true)
        }
        guard let attributed = attributedText(view), attributed.length > 0,
              let hash = glyphHash(attributed, view, box, ctx) else { return nil }
        return ImageWireframe(id: id, x: box.x, y: box.y, width: box.width, height: box.height,
                              resourceId: hash, mimeType: "image/png")
    }

    private func glyphHash(_ attributed: NSAttributedString, _ view: UIView, _ box: TextBox,
                           _ ctx: MapperContext) -> String? {
        let attrs = attributed.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        let style = attrs[.paragraphStyle] as? NSParagraphStyle
        let topAligned = verticalAlign(view) == "top"
        let key = GlyphKey(
            text: attributed.string, fontName: font?.fontName ?? "", pointSize: font?.pointSize ?? 0,
            color: (attrs[.foregroundColor] as? UIColor)?.resolvedColor(with: view.traitCollection).replayHexRGBA ?? "",
            alignment: style?.alignment.rawValue ?? -1,
            minimumLineHeight: style?.minimumLineHeight ?? 0, maximumLineHeight: style?.maximumLineHeight ?? 0,
            baselineOffset: (attrs[.baselineOffset] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0,
            width: box.width, height: box.height, topAligned: topAligned)
        if let hit = glyphCache[key] { return hit }

        let size = CGSize(width: box.width, height: box.height)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        format.opaque = false
        var bytes: Data?
        view.traitCollection.performAsCurrent {
            bytes = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                let y = topAligned ? 0 : (size.height - attributed.boundingRect(
                    with: CGSize(width: size.width, height: .greatestFiniteMagnitude),
                    options: options, context: nil).height) / 2
                attributed.draw(with: CGRect(x: 0, y: y, width: size.width, height: size.height),
                                options: options, context: nil)
            }.pngData()
        }
        guard let bytes else { return nil }
        let hash = md5Hex(bytes)
        ctx.resources.write(hash: hash, mimeType: "image/png", bytes: bytes)
        if glyphCache.count >= Self.glyphCacheLimit { glyphCache.removeAll() }
        glyphCache[key] = hash
        return hash
    }

    private func text(_ view: UIView, _ extract: Extracted, _ ctx: MapperContext) -> TextWireframe? {
        guard !extract.content.isEmpty else { return nil }

        let box = textBox(view, ctx)
        guard box.height >= 2 else { return nil }
        let facts = layoutFacts(view)
        let wireText = ctx.maskText(extract.content, kind: extract.kind)
        let masked = ctx.isTextMasked(extract.kind)
        let fieldMasked = masked && view is UITextField
        return TextWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: box.x, y: box.y, width: box.width, height: box.height,
            text: wireText,
            textColor: drawnTextColor(view, extract.color)?.replayHexRGBA,
            textSize: extract.font.map { Double($0.pointSize) * projectedScaleY(view) },
            textAlign: extract.alignment.replayTextAlign,
            verticalAlign: verticalAlign(view),
            fontWeight: weight(extract.font),
            italic: extract.font?.replayItalic,
            textDecoration: decoration(view),
            truncationMode: fieldMasked ? nil : facts.truncationMode,
            lineBreaks: lineBreaks(facts, wireText: wireText, masked: masked),
            maxLineWidth: maxLineWidth(facts, wireText: wireText, masked: masked, scaleX: projectedScaleX(view)),
            lineHeight: lineHeight(view, facts, font: extract.font, height: box.height),
            scrollX: fieldMasked ? nil : facts.scrollX.flatMap { x in
                let wire = (x * projectedScaleX(view)).rounded()
                return wire >= 1 ? Int(wire) : nil
            },
            masked: masked ? true : nil
        )
    }

    private func projectedScaleY(_ view: UIView) -> Double {
        let b = view.bounds
        guard b.height > 0 else { return 1 }
        let top = view.convert(CGPoint(x: b.midX, y: b.minY), to: nil)
        let bottom = view.convert(CGPoint(x: b.midX, y: b.maxY), to: nil)
        let sy = Double(hypot(bottom.x - top.x, bottom.y - top.y) / b.height)
        return abs(sy - 1) <= 0.001 ? 1 : sy
    }

    private func projectedScaleX(_ view: UIView) -> Double {
        let b = view.bounds
        guard b.width > 0 else { return 1 }
        let left = view.convert(CGPoint(x: b.minX, y: b.midY), to: nil)
        let right = view.convert(CGPoint(x: b.maxX, y: b.midY), to: nil)
        let sx = Double(hypot(right.x - left.x, right.y - left.y) / b.width)
        return abs(sx - 1) <= 0.001 ? 1 : sx
    }

    private struct LayoutFacts {
        var truncationMode: String?
        var lines: Lines?
        var pitch: CGFloat?
        var scrollX: Double?
    }

    private func layoutFacts(_ view: UIView) -> LayoutFacts {
        if let textView = view as? UITextView {
            let container = textView.textContainer
            let lines = lay(textView.attributedText, width: container.size.width,
                            lineFragmentPadding: container.lineFragmentPadding,
                            usesFontLeading: true).lines
            return LayoutFacts(lines: lines, pitch: lines?.pitch)
        }
        guard view.bounds.width > 0, view.bounds.height > 0 else { return LayoutFacts() }

        switch view {
        case let label as UILabel:
            let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let truncated: Bool
            if label.numberOfLines == 1 {
                truncated = label.sizeThatFits(unbounded).width > label.bounds.width + 0.5
            } else {
                let needed = label.textRect(
                    forBounds: CGRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude),
                    limitedToNumberOfLines: 0)
                truncated = needed.height > label.bounds.height + 0.5
            }
            let pass = label.adjustsFontSizeToFitWidth ? nil : labelLines(label)
            let lines = label.numberOfLines != 1 || pass?.breaks.isEmpty == true ? pass : nil
            let overLimit = lines.map { label.numberOfLines > 0 && $0.breaks.count + 1
                - ($0.breaks.last == $0.length ? 1 : 0) > label.numberOfLines } ?? false
            return LayoutFacts(truncationMode: truncated || overLimit
                                   ? wireTruncationMode(label.lineBreakMode) : nil,
                               lines: lines, pitch: pass?.pitch)
        case let field as UITextField:
            let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let truncated = field.sizeThatFits(unbounded).width > field.bounds.width + 0.5
                || (field.attributedText?.size().width ?? 0) > field.textRect(forBounds: field.bounds).width + 0.5
            let typing = field.isEditing && !(field.text ?? "").isEmpty
            return LayoutFacts(truncationMode: truncated ? (typing ? "clip" : "tail") : nil,
                               scrollX: typing && truncated ? fieldScrollX(field) : nil)
        case _ where rnText(view) == .paper:
            guard let storage = attributedText(view) as? NSTextStorage,
                  let layout = storage.layoutManagers.first, let container = layout.textContainers.first
            else { return LayoutFacts() }
            let laid = lay(storage, width: container.size.width, height: container.size.height,
                           lineFragmentPadding: container.lineFragmentPadding,
                           usesFontLeading: layout.usesFontLeading, maxLines: container.maximumNumberOfLines)
            return LayoutFacts(truncationMode: laid.cut ? wireTruncationMode(container.lineBreakMode) : nil,
                               lines: laid.lines, pitch: laid.lines?.pitch)
        case _ where rnText(view) == .fabric:
            guard let insets = rnInsets(view), let paragraph = rnParagraph(view),
                  let attributed = attributedText(view) else { return LayoutFacts() }
            let laid = lay(attributed,
                           width: view.bounds.width - insets.left - insets.right,
                           height: view.bounds.height - insets.top - insets.bottom,
                           lineFragmentPadding: 0, usesFontLeading: false, maxLines: paragraph.lines)
            guard laid.cut else { return LayoutFacts(lines: laid.lines, pitch: laid.lines?.pitch) }
            return LayoutFacts(truncationMode: paragraph.lines == 0
                                   ? "clip" : ["clip", "head", "tail", "middle"][paragraph.mode],
                               pitch: laid.lines?.pitch)
        default:
            return LayoutFacts()
        }
    }

    private struct Lines { let breaks: [Int]; let length: Int; let widest: CGFloat; let pitch: CGFloat? }

    private func lay(_ text: NSAttributedString, width: CGFloat, height: CGFloat = .greatestFiniteMagnitude,
                     lineFragmentPadding: CGFloat, usesFontLeading: Bool = false,
                     maxLines: Int = 0) -> (cut: Bool, lines: Lines?) {
        guard width > 0, width.isFinite else { return (false, nil) }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        layout.usesFontLeading = usesFontLeading
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = lineFragmentPadding
        container.maximumNumberOfLines = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var starts: [Int] = []
        var widest: CGFloat = 0
        let chars = text.string as NSString
        var pitch: CGFloat?
        var previous: (minY: CGFloat, endsParagraph: Bool)?
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            let line = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            starts.append(line.location)
            if pitch == nil, let previous, !previous.endsParagraph { pitch = rect.minY - previous.minY }
            previous = (rect.minY, line.length > 0 && UnicodeScalar(chars.character(at: NSMaxRange(line) - 1))
                .map(CharacterSet.newlines.contains) == true)
            var end = NSMaxRange(line)
            while end > line.location, let u = UnicodeScalar(chars.character(at: end - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(u) { end -= 1 }
            guard end > line.location else { return }
            let trimmed = layout.glyphRange(forCharacterRange: NSRange(location: line.location, length: end - line.location),
                                            actualCharacterRange: nil)
            widest = max(widest, layout.boundingRect(forGlyphRange: trimmed, in: container).width)
        }
        let fragments = starts.count
        if layout.extraLineFragmentTextContainer != nil { starts.append(text.length) }
        let cut = layout.usedRect(for: container).height > height + 0.5 || (maxLines > 0 && fragments > maxLines)
        return (cut, Lines(breaks: Array(starts.dropFirst()), length: text.length, widest: widest, pitch: pitch))
    }

    private func labelLines(_ label: UILabel) -> Lines? {
        guard let source = label.attributedText, source.length > 0 else { return nil }
        let text = NSMutableAttributedString(attributedString: source)
        let full = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            style.lineBreakMode = label.lineBreakMode == .byCharWrapping ? .byCharWrapping : .byWordWrapping
            if #available(iOS 14.0, *), style.lineBreakStrategy.isEmpty {
                style.lineBreakStrategy = label.lineBreakStrategy
            }
            text.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return lay(text, width: label.bounds.width, lineFragmentPadding: 0).lines
    }

    private func lineBreaks(_ facts: LayoutFacts, wireText: String, masked: Bool) -> [Int]? {
        guard let lines = facts.lines, !lines.breaks.isEmpty, facts.truncationMode == nil,
              wireText.utf16.count == lines.length, !(masked && wireText == "***") else { return nil }
        let valid = zip([0] + lines.breaks, lines.breaks).allSatisfy { $0 < $1 } && lines.breaks.last! <= lines.length
        return valid ? lines.breaks : nil
    }

    private func lineHeight(_ view: UIView, _ facts: LayoutFacts, font: UIFont?, height boxHeight: Double) -> Double? {
        var styles: [NSParagraphStyle] = []
        if let field = view as? UITextField, let style = field.defaultTextAttributes[.paragraphStyle] as? NSParagraphStyle {
            styles.append(style)
        }
        for string in [attributedText(view), (view as? UITextField)?.attributedPlaceholder].compactMap({ $0 }) {
            string.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: string.length)) { value, _, _ in
                if let style = value as? NSParagraphStyle { styles.append(style) }
            }
        }
        guard !styles.contains(where: { $0.lineSpacing > 0 }) else { return nil }
        if (view as? UILabel)?.adjustsFontSizeToFitWidth == true || rnAdjustsFontSizeToFit(view) { return nil }
        if let text = attributedText(view), spillsPitch(text) { return nil }
        let own = styles.contains { $0.minimumLineHeight != 0 || $0.maximumLineHeight != 0
            || $0.lineHeightMultiple != 0 || $0.lineSpacing != 0 }
        guard let height = facts.pitch ?? (own ? nil : font?.lineHeight) else { return nil }
        let scaled = Double(height) * projectedScaleY(view)
        guard scaled.isFinite, scaled > 0 else { return nil }
        if facts.truncationMode == nil {
            let drawn = facts.lines.map { $0.breaks.count + 1 - ($0.breaks.last == $0.length ? 1 : 0) } ?? 1
            if Double(drawn) * scaled > boxHeight + 1 { return nil }
        }
        return scaled
    }

    private func spillsPitch(_ text: NSAttributedString) -> Bool {
        var spaced = false
        (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length),
                                                      options: .byParagraphs) { _, range, _, stop in
            guard range.location > 0, range.location < text.length else { return }
            if (text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?
                .paragraphSpacingBefore ?? 0 > 0 { spaced = true; stop.pointee = true }
        }
        var heights = Set<CGFloat>()
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let font = value as? UIFont { heights.insert(font.lineHeight) }
        }
        return spaced || heights.count > 1
    }

    private func rnAdjustsFontSizeToFit(_ view: UIView) -> Bool {
        guard rnText(view) == .fabric,
              let raw = ivarBytes(view, "_paragraphAttributes", encodingPrefix: Self.paragraphAttributesEncoding)
        else { return false }
        return raw.loadUnaligned(fromByteOffset: 12, as: UInt8.self) != 0
    }

    private func maxLineWidth(_ facts: LayoutFacts, wireText: String, masked: Bool, scaleX: Double) -> Int? {
        guard let lines = facts.lines, !masked, facts.truncationMode == nil,
              wireText.utf16.count == lines.length else { return nil }
        let width = Int((Double(lines.widest) * scaleX).rounded())
        return width >= 1 ? width : nil
    }

    private static let layoutMetricsEncoding =
        #"{LayoutMetrics="frame"{Rect="origin"{Point="x"d"y"d}"size"{Size="width"d"height"d}}"contentInsets"{RectangleEdges<double>="left"d"top"d"right"d"bottom"d}"#
    private static let paragraphAttributesEncoding =
        #"{ParagraphAttributes="maximumNumberOfLines"i"ellipsizeMode"i"textBreakStrategy"i"adjustsFontSizeToFit"B"#

    private func ivarBytes(_ view: UIView, _ name: String, encodingPrefix: String) -> UnsafeRawPointer? {
        guard let ivar = class_getInstanceVariable(type(of: view), name) else { return nil }
        let encoding = ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? ""
        guard encoding.isEmpty || encoding.hasPrefix(encodingPrefix) else { return nil }
        return UnsafeRawPointer(Unmanaged.passUnretained(view).toOpaque()).advanced(by: ivar_getOffset(ivar))
    }

    private func rnInsets(_ view: UIView) -> UIEdgeInsets? {
        guard let raw = ivarBytes(view, "_layoutMetrics", encodingPrefix: Self.layoutMetricsEncoding) else { return nil }
        let d = (0..<8).map { raw.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) }
        let w = Double(view.bounds.width), h = Double(view.bounds.height)
        guard d.allSatisfy(\.isFinite), abs(d[2] - w) <= 0.5, abs(d[3] - h) <= 0.5,
              d[4...].allSatisfy({ $0 >= 0 }), d[4] + d[6] < w, d[5] + d[7] < h else { return nil }
        return UIEdgeInsets(top: d[5], left: d[4], bottom: d[7], right: d[6])
    }

    private func rnParagraph(_ view: UIView) -> (lines: Int, mode: Int)? {
        guard let raw = ivarBytes(view, "_paragraphAttributes", encodingPrefix: Self.paragraphAttributesEncoding)
        else { return nil }
        let lines = raw.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        let mode = raw.loadUnaligned(fromByteOffset: 4, as: Int32.self)
        let adjustsFontSizeToFit = raw.loadUnaligned(fromByteOffset: 12, as: UInt8.self) != 0
        guard lines >= 0, (0...3).contains(mode), !adjustsFontSizeToFit else { return nil }
        return (Int(lines), Int(mode))
    }

    private func wireTruncationMode(_ lineBreak: NSLineBreakMode) -> String {
        switch lineBreak {
        case .byTruncatingTail: return "tail"
        case .byTruncatingHead: return "head"
        case .byTruncatingMiddle: return "middle"
        case .byClipping: return "clip"
        case .byWordWrapping, .byCharWrapping: return "clip"
        @unknown default: return "clip"
        }
    }

    private struct TextBox { let x, y, width, height: Double }

    private func textBox(_ view: UIView, _ ctx: MapperContext) -> TextBox {
        let full = TextBox(x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height)
        guard view.bounds.width > 0, view.bounds.height > 0 else { return full }

        let local: CGRect
        switch view {
        case let field as UITextField:
            local = field.textRect(forBounds: field.bounds)
        case let textView as UITextView:
            let inset = textView.textContainerInset
            let pad = textView.textContainer.lineFragmentPadding
            local = CGRect(x: inset.left + pad, y: inset.top,
                           width: textView.bounds.width - inset.left - inset.right - 2 * pad,
                           height: textView.bounds.height - inset.top - inset.bottom)
        case _ where rnText(view) == .fabric:
            guard let insets = rnInsets(view) else { return full }
            local = view.bounds.inset(by: insets)
        case _ where rnText(view) == .paper:
            guard let frame = (view.value(forKey: "contentFrame") as? NSValue)?.cgRectValue,
                  isInside(frame, view.bounds) else { return full }
            local = frame
        default:
            return full
        }
        guard local.width > 0, local.height > 0 else { return full }
        return TextBox(x: ctx.x + Double(local.minX), y: ctx.y + Double(local.minY),
                       width: Double(local.width), height: Double(local.height))
    }

    private func isInside(_ frame: CGRect, _ bounds: CGRect) -> Bool {
        let o = frame.origin, s = frame.size
        return [o.x, o.y, s.width, s.height].allSatisfy(\.isFinite) && s.width > 0 && s.height > 0
            && o.x >= -0.5 && o.y >= -0.5
            && o.x + s.width <= bounds.width + 0.5 && o.y + s.height <= bounds.height + 0.5
    }

    private struct Extracted {
        let content: String
        let color: UIColor?
        let font: UIFont?
        let alignment: NSTextAlignment
        let kind: TextKind
    }

    private func extract(_ view: UIView) -> Extracted? {
        switch view {
        case let label as UILabel:
            return Extracted(content: label.text ?? "", color: label.textColor,
                             font: label.font, alignment: label.textAlignment, kind: .static)
        case let field as UITextField:
            let typed = field.text ?? ""
            if typed.isEmpty {
                return Extracted(content: field.placeholder ?? "", color: placeholderColor(field),
                                 font: field.font, alignment: field.textAlignment, kind: Self.fieldKind(field))
            }
            let shown = field.isSecureTextEntry ? String(repeating: "•", count: typed.count) : typed
            return Extracted(content: shown, color: field.textColor,
                             font: field.font, alignment: field.textAlignment, kind: Self.fieldKind(field))
        case let textView as UITextView:
            return Extracted(content: textView.text ?? "", color: textView.textColor,
                             font: textView.font, alignment: textView.textAlignment, kind: Self.fieldKind(textView))
        case _ where isRNText(view):
            guard let attributed = attributedText(view) else { return nil }
            let attrs = attributed.length > 0 ? attributed.attributes(at: 0, effectiveRange: nil) : [:]
            let style = attrs[.paragraphStyle] as? NSParagraphStyle
            return Extracted(content: attributed.string, color: attrs[.foregroundColor] as? UIColor,
                             font: attrs[.font] as? UIFont, alignment: style?.alignment ?? .left, kind: .static)
        default:
            return nil
        }
    }

    private func drawnTextColor(_ view: UIView, _ color: UIColor?) -> UIColor? {
        guard let color else { return nil }
        let resolved = color.resolvedColor(with: view.traitCollection)
        if #unavailable(iOS 27.0), let action = alertAction(rendering: view) {
            let drawn: UIColor = action.style == .destructive ? .systemRed : view.tintColor
            return drawn.resolvedColor(with: view.traitCollection)
        }
        if resolved.replayIsNearWhite, view.replayIsUnderVibrancy {
            return UIColor.secondaryLabel.resolvedColor(with: view.traitCollection)
        }
        return resolved
    }

    private func alertAction(rendering view: UIView) -> UIAlertAction? {
        guard let label = view as? UILabel, let text = label.text, !text.isEmpty else { return nil }
        var responder: UIResponder? = view.next
        while let current = responder {
            if let alert = current as? UIAlertController {
                return alert.actions.first { $0.title == text }
            }
            responder = current.next
        }
        return nil
    }

    private func placeholderColor(_ field: UITextField) -> UIColor {
        if let attributed = field.attributedPlaceholder, attributed.length > 0,
           let color = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor {
            return color
        }
        return .placeholderText
    }

    private func fieldScrollX(_ field: UITextField) -> Double? {
        guard field.effectiveUserInterfaceLayoutDirection == .leftToRight,
              CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(
                  NSAttributedString(string: field.text ?? "")), 0, nil) <= 0 else { return nil }
        let start = field.convert(field.caretRect(for: field.beginningOfDocument), from: field.textInputView)
        return Double(field.textRect(forBounds: field.bounds).minX - start.minX)
    }

    private static let sensitiveContentTypes: Set<UITextContentType> = [
        .password, .newPassword, .oneTimeCode,
        .emailAddress, .telephoneNumber, .creditCardNumber,
        .fullStreetAddress, .streetAddressLine1, .streetAddressLine2,
        .addressCity, .addressState, .addressCityAndState, .postalCode,
    ]
    private static let sensitiveKeyboardTypes: Set<UIKeyboardType> = [.emailAddress, .phonePad, .namePhonePad]

    static func fieldKind(_ field: UITextField) -> TextKind {
        if field.isSecureTextEntry { return .sensitiveInput }
        if let ct = field.textContentType, Self.sensitiveContentTypes.contains(ct) { return .sensitiveInput }
        if Self.sensitiveKeyboardTypes.contains(field.keyboardType) { return .sensitiveInput }
        return .input
    }

    static func fieldKind(_ view: UITextView) -> TextKind {
        if view.isSecureTextEntry { return .sensitiveInput }
        if let ct = view.textContentType, Self.sensitiveContentTypes.contains(ct) { return .sensitiveInput }
        return .input
    }

    private func weight(_ font: UIFont?) -> String? {
        guard let font else { return nil }
        if let bold = font.replayFontWeight { return bold }
        guard let w = (CTFontCopyTraits(font as CTFont) as NSDictionary)[kCTFontWeightTrait] as? NSNumber
        else { return nil }
        let v = CGFloat(w.doubleValue)
        let inBand = v >= UIFont.Weight.medium.rawValue - 0.01 && v < UIFont.Weight.semibold.rawValue - 0.01
        return inBand ? "medium" : nil
    }

    private func verticalAlign(_ view: UIView) -> String? {
        if view is UITextView { return nil }
        return isRNText(view) ? "top" : "center"
    }

    private func decoration(_ view: UIView) -> String? {
        guard let attributed = attributedText(view), attributed.length > 0 else { return nil }
        let attrs = attributed.attributes(at: 0, effectiveRange: nil)
        let strike = (attrs[.strikethroughStyle] as? NSNumber)?.intValue ?? 0
        let underline = (attrs[.underlineStyle] as? NSNumber)?.intValue ?? 0
        switch (underline != 0, strike != 0) {
        case (true, true): return "underline line-through"
        case (false, true): return "line-through"
        case (true, false): return "underline"
        case (false, false): return nil
        }
    }

    private func attributedText(_ view: UIView) -> NSAttributedString? {
        switch view {
        case let label as UILabel: return label.attributedText
        case let field as UITextField: return field.attributedText
        case let textView as UITextView: return textView.attributedText
        case _ where rnText(view) == .fabric: return view.value(forKey: Self.attributedTextKey) as? NSAttributedString
        case _ where rnText(view) == .paper: return view.value(forKey: "textStorage") as? NSTextStorage
        default: return nil
        }
    }
}

private func md5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

extension UIFont {
    @_spi(Engine) public var replayFontWeight: String? {
        fontDescriptor.symbolicTraits.contains(.traitBold) ? "bold" : nil
    }
    @_spi(Engine) public var replayItalic: Bool? {
        fontDescriptor.symbolicTraits.contains(.traitItalic) ? true : nil
    }
}

extension NSTextAlignment {
    @_spi(Engine) public var replayTextAlign: String {
        switch self {
        case .center: return "center"
        case .right: return "right"
        default: return "left"
        }
    }
}
