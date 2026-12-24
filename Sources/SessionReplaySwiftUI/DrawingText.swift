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
@MainActor
enum DrawingText {
    struct Line { let text: String; let x: CGFloat; let baseline: CGFloat; let size: CGFloat; let font: String; let color: ResolvedColor }

    static func lines(_ description: String) -> (lines: [Line], fills: [Fill], opaque: Bool)? {
        guard description.utf8.count <= 65_536, let root = SExp.parse(description), root.name == "display-list" else { return nil }
        var runs: [Run] = [], fills: [Fill] = [], opaque = false
        func visit(_ n: SExp) -> Bool {
            switch n.name {
            case "display-list", "layer", "contents": return n.children.allSatisfy(visit)
            case "draw-layer":
                guard #unavailable(iOS 17) else { return false }
                return n.children.allSatisfy { $0.name == "layer" && $0.children.allSatisfy { $0.name == "contents" } && visit($0) }
            case "draw" where n.children.contains { $0.name == "glyphs" }:
                guard let run = Run(n) else { return false }
                runs.append(run)
                return true
            case "draw":
                if runs.isEmpty, fills.count < 16, let fill = Fill(n) { fills.append(fill); return true }
                opaque = true
                return n.children.allSatisfy { $0.allOps.allSatisfy(DrawingRaster.ops.contains) }
            default:
                return false
            }
        }
        guard visit(root), !runs.isEmpty else { return nil }
        var baselines: [[Run]] = [], groups: [[Run]] = []
        for run in runs.sorted(by: { $0.baseline < $1.baseline }) {
            if let last = baselines.last?.last, abs(last.baseline - run.baseline) < 0.5 { baselines[baselines.count - 1].append(run) }
            else { baselines.append([run]) }
        }
        for line in baselines {
            for (i, run) in line.sorted(by: { $0.glyphs[0].x < $1.glyphs[0].x }).enumerated() {
                if i > 0, let last = groups.last?.last, run.glyphs[0].x - last.end <= 0.15 * run.size { groups[groups.count - 1].append(run) }
                else { groups.append([run]) }
            }
        }
        let lines = groups.compactMap { group -> Line? in
            let glyphs = group.flatMap(\.glyphs)
            guard let start = glyphs.firstIndex(where: { !$0.text.allSatisfy(\.isWhitespace) }),
                  let style = group.max(by: { $0.glyphs.count < $1.glyphs.count }) else { return nil }
            let text = glyphs[start...].map(\.text).joined()
            return Line(text: String(text.reversed().drop(while: \.isWhitespace).reversed()), x: glyphs[start].x,
                        baseline: style.baseline, size: style.size, font: style.font, color: style.color)
        }
        return (lines, fills, opaque)
    }

    static func bold(_ font: String) -> Bool {
        if let axis = font.range(of: "wght"), let v = UInt32(font[axis.upperBound...].prefix(while: \.isHexDigit), radix: 16) {
            return v >= 0x24E_0000
        }
        return ["Semibold", "Bold", "Heavy", "Black"].contains { font.contains($0) }
    }

    static func italic(_ font: String) -> Bool { font.contains("Italic") || font.contains("Oblique") }

    struct Fill {
        let rect: CGRect, radius: CGFloat, color: ResolvedColor

        init?(_ draw: SExp) {
            var ctm: [CGFloat] = [], box: [CGFloat] = [], radius: CGFloat = 0, center: [CGFloat] = [], rgb = "", space = "srgb"
            for op in draw.children {
                let atom = op.atoms.first ?? "", n = Run.numbers(atom)
                switch op.name {
                case "CTM": ctm = n
                case "rect": box = n
                case "ellipse" where n.count == 4: box = n; radius = min(n[2], n[3]) / 2
                case "circle": center = n
                case "radius", "corner-radius": radius = n.first ?? -1
                case "color": rgb = atom
                case "color-space": space = atom
                case "headroom", "corner-style": break
                default: return nil
                }
            }
            if center.count == 2 { box = [center[0] - radius, center[1] - radius, 2 * radius, 2 * radius] }
            guard ctm.count == 6, ctm[0] == 1, ctm[1] == 0, ctm[2] == 0, ctm[3] == 1, box.count == 4, radius >= 0,
                  let color = Run.rgb(rgb, space: space) else { return nil }
            rect = CGRect(x: box[0] + ctm[4], y: box[1] + ctm[5], width: box[2], height: box[3])
            self.radius = radius
            self.color = color
        }
    }

    @MainActor private struct Run {
        let glyphs: [(text: String, x: CGFloat)]
        let baseline: CGFloat, size: CGFloat, font: String, color: ResolvedColor
        let end: CGFloat

        init?(_ draw: SExp) {
            var ctm: [CGFloat] = [], font: String?, names: [Substring] = [], positions: [CGFloat] = []
            var rgb = "", space = "srgb", clips: [SExp] = []
            for op in draw.children {
                let atom = op.atoms.first ?? ""
                switch op.name {
                case "CTM": ctm = Self.numbers(atom)
                case "font" where atom.hasPrefix("name(") && atom.hasSuffix(")"): font = String(atom.dropFirst(5).dropLast())
                case "glyphs": names = atom.split(separator: " ")
                case "positions": positions = Self.numbers(atom)
                case "color": rgb = atom
                case "color-space": space = atom
                case "rendering-style": break
                case "clip": clips.append(op)
                default: return nil
                }
            }
            guard ctm.count == 6, abs(ctm[1]) < 0.001, abs(ctm[2]) < 0.001, ctm[0] > 0, ctm[3] < 0, let font,
                  let color = Self.rgb(rgb, space: space),
                  !names.isEmpty, positions.count == names.count * 2 else { return nil }
            var glyphs: [(String, CGFloat)] = []
            for (i, name) in names.enumerated() {
                guard name.first == "\\", let text = GlyphNames.decode(String(name.dropFirst()), font: font) else { return nil }
                glyphs.append((text, ctm[4] + ctm[0] * positions[2 * i]))
            }
            for clip in clips {
                guard clip.atoms.isEmpty, clip.children.allSatisfy({ ["CTM", "rect"].contains($0.name) }),
                      clip.children.first(where: { $0.name == "CTM" }).map({ Self.numbers($0.atoms.first ?? "") == [1, 0, 0, 1, 0, 0] }) ?? true,
                      let r = clip.children.first(where: { $0.name == "rect" }).map({ Self.numbers($0.atoms.first ?? "") }), r.count == 4,
                      CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).contains(CGPoint(x: glyphs[0].1, y: ctm[5])) else { return nil }
            }
            self.glyphs = glyphs
            end = glyphs[glyphs.count - 1].1
                + (glyphs[glyphs.count - 1].0 as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: ctm[0])]).width
            baseline = ctm[5]
            size = -ctm[3]
            self.font = font
            self.color = color
        }

        nonisolated static func numbers(_ atom: String) -> [CGFloat] {
            let parts = atom.split { " ;[],".contains($0) }
            let values = parts.compactMap { Double($0) }
            return values.count == parts.count ? values.map { CGFloat($0) } : []
        }

        nonisolated static func rgb(_ atom: String, space: String = "srgb") -> ResolvedColor? {
            let spaces: [String: Color.RGBColorSpace] = ["srgb": .sRGB, "linear-srgb": .sRGBLinear]
            guard let colorSpace = spaces[space], let open = atom.firstIndex(of: "("), atom.hasSuffix(")"),
                  ["rgb", "rgba"].contains(atom[..<open]) else { return nil }
            let v = numbers(String(atom[atom.index(after: open)...].dropLast())).map(Float.init)
            guard v.count == (atom.hasPrefix("rgba") ? 4 : 3) else { return nil }
            return ResolvedColor(colorSpace: colorSpace, red: v[0], green: v[1], blue: v[2], opacity: v.count == 4 ? v[3] : 1)
        }
    }
}

@available(iOS 15, *)
@MainActor
enum GlyphNames {
    private static let system: [String: String] = {
        let base = UIFont.systemFont(ofSize: 17)
        return [nil, .serif, .monospaced, .rounded].reduce(into: [:]) { (map: inout [String: String], design: UIFontDescriptor.SystemDesign?) in
            let font = design.flatMap { base.fontDescriptor.withDesign($0) }.map { UIFont(descriptor: $0, size: 17) } ?? base
            map.merge(names(of: font as CTFont)) { kept, _ in kept }
        }
    }()
    private static let faces: [(prefix: String, names: [String: String])] = {
        let base = UIFont.systemFont(ofSize: 17)
        return [nil, .serif, .monospaced, .rounded].map { (design: UIFontDescriptor.SystemDesign?) in
            let font = design.flatMap { base.fontDescriptor.withDesign($0) }.map { UIFont(descriptor: $0, size: 17) } ?? base
            return (String(font.fontName.prefix { $0 != "-" }) + "-", names(of: font as CTFont))
        }
    }()
    private static var named: [String: [String: String]] = [:]

    static func decode(_ name: String, font: String) -> String? {
        if !font.hasPrefix("."), named[font] == nil {
            let ct = CTFontCreateWithName(font as CFString, 17, nil)
            named[font] = CTFontCopyPostScriptName(ct) as String == font ? names(of: ct) : [:]
        }
        let face = font.hasPrefix(".") ? faces.first { font.hasPrefix($0.prefix) }?.names[name] : nil
        guard let text = face ?? lookup(name, named[font]), !text.isEmpty, text.unicodeScalars.allSatisfy(isPrintableLTR) else { return nil }
        return text
    }

    private static func lookup(_ name: String, _ own: [String: String]?) -> String? {
        if let hit = (own ?? system)[name] { return hit }
        if name.hasPrefix("uni"), name.count > 3, (name.count - 3) % 4 == 0 {
            let hex = Array(name.dropFirst(3))
            var text = ""
            for at in stride(from: 0, to: hex.count, by: 4) {
                guard let scalar = UInt32(String(hex[at..<at + 4]), radix: 16).flatMap(Unicode.Scalar.init) else { return nil }
                text.unicodeScalars.append(scalar)
            }
            return text
        }
        if name.hasPrefix("u"), (5...7).contains(name.count), let scalar = UInt32(name.dropFirst(), radix: 16).flatMap(Unicode.Scalar.init) {
            return String(scalar)
        }
        if own == nil, let dot = name.lastIndex(of: "."), dot > name.startIndex { return lookup(String(name[..<dot]), own) }
        if name.contains("_") {
            let parts = name.split(separator: "_", omittingEmptySubsequences: false).map { lookup(String($0), own) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }.joined()
        }
        return nil
    }

    private static func names(of font: CTFont) -> [String: String] {
        let cg = CTFontCopyGraphicsFont(font, nil)
        var map: [String: String] = [:]
        for range in [0x20...0x7E, 0xA0...0xFF, 0x370...0x52F, 0x2010...0x205E, 0x2070...0x209F, 0x20A0...0x20CF,
                      0x2100...0x21FF, 0x100...0x36F, 0x1E00...0x1FFF] {
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                var units = Array(String(scalar).utf16), glyph = [CGGlyph](repeating: 0, count: units.count)
                guard CTFontGetGlyphsForCharacters(font, &units, &glyph, units.count), glyph[0] != 0,
                      let name = cg.name(for: glyph[0]) as String?, map[name] == nil else { continue }
                map[name] = String(scalar)
            }
        }
        return map
    }

    private static func isPrintableLTR(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return false
        default: return ![0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF]
            .contains { $0.contains(Int(s.value)) }
        }
    }
}

struct SExp {
    var name: String
    var atoms: [String] = []
    var children: [SExp] = []

    var allOps: [String] { [name] + children.flatMap(\.allOps) }

    static func parse(_ text: String) -> SExp? {
        let b = Array(text.utf8)
        var i = 0
        func skipSpace() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x09 { i += 1 } }
        func node() -> SExp? {
            guard i < b.count, b[i] == UInt8(ascii: "(") else { return nil }
            i += 1
            var n = SExp(name: word())
            while true {
                skipSpace()
                guard i < b.count else { return nil }
                switch b[i] {
                case UInt8(ascii: ")"): i += 1; return n
                case UInt8(ascii: "("): guard let child = node() else { return nil }; n.children.append(child)
                case UInt8(ascii: "\""):
                    let start = i + 1
                    i = start
                    while i < b.count, b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
                    guard i < b.count else { return nil }
                    n.atoms.append(String(decoding: b[start..<i], as: UTF8.self))
                    i += 1
                case UInt8(ascii: "["):
                    let start = i
                    while i < b.count, b[i] != UInt8(ascii: "]") { i += 1 }
                    guard i < b.count else { return nil }
                    i += 1
                    n.atoms.append(String(decoding: b[start..<i], as: UTF8.self))
                default:
                    let atom = word()
                    guard !atom.isEmpty else { return nil }
                    n.atoms.append(atom)
                }
            }
        }
        func word() -> String {
            let start = i
            while i < b.count, !" \n\t()\"[".utf8.contains(b[i]) { i += 1 }
            return String(decoding: b[start..<i], as: UTF8.self)
        }
        skipSpace()
        guard let root = node() else { return nil }
        skipSpace()
        return i == b.count ? root : nil
    }
}

@available(iOS 15, *)
extension DisplayListWalk {
    func glyphText(_ lines: [DrawingText.Line], ink: CGRect, origin: CGPoint, local: CGAffineTransform, slot: String,
                   _ ctx: MapperContext) -> [Wireframe] {
        let k = hypot(local.c, local.d)
        return lines.enumerated().map { i, line in
            let font = UIFont.systemFont(ofSize: line.size)
            let rect = CGRect(x: line.x, y: line.baseline - font.ascender, width: max(ink.maxX - line.x, line.size),
                              height: font.lineHeight)
            let box = toRoot(rect.offsetBy(dx: -origin.x, dy: -origin.y).applying(local))
            let shown = ctx.maskText(line.text, kind: .static)
            return .text(TextWireframe(
                id: ctx.id(for: i == 0 ? slot : "\(slot):l\(i)"), x: box.minX, y: box.minY, width: box.width, height: box.height,
                text: shown, textColor: ColorMatrix.apply(mapping.filters, to: line.color).replayHex,
                textSize: Double(line.size * k), textAlign: "left", verticalAlign: "top",
                fontWeight: DrawingText.bold(line.font) ? "bold" : nil, italic: DrawingText.italic(line.font) ? true : nil,
                masked: ctx.isTextMasked(.static) ? true : nil))
        }
    }
}
