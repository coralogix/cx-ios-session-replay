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

import CoreGraphics
import Foundation

@MainActor
@available(iOS 15, *)
enum RBDescription {
    static func of(_ contents: NSObject) -> String? {
        let own = contents.debugDescription
        if own.hasPrefix("(display-list") { return own }
        guard #unavailable(iOS 17) else { return nil }
        guard let (data, fonts) = encoded(contents) else { return nil }
        return translate(data, fonts: fonts)
    }

    @objc private final class FontTap: NSObject {
        var fonts: [CGFont] = []
        @objc func encodedCGFontData(_ font: CGFont, error: UnsafeMutablePointer<NSError?>?) -> NSData? {
            fonts.append(font)
            return Data("\(fonts.count - 1)".utf8) as NSData
        }
    }

    private typealias Encode = @convention(c) (NSObject, Selector, AnyObject?, UnsafeMutablePointer<NSError?>?) -> NSData?
    private static let encode = NSSelectorFromString("encodedDataForDelegate:error:")

    static func encoded(_ contents: NSObject) -> (Data, [CGFont])? {
        guard contents.responds(to: encode), let imp = contents.method(for: encode) else { return nil }
        let tap = FontTap()
        var error: NSError?
        guard let data = unsafeBitCast(imp, to: Encode.self)(contents, encode, tap, &error) as Data?, !data.isEmpty
        else { return nil }
        return (data, tap.fonts)
    }

    struct Message {
        enum Value { case varint(UInt64), fixed64(UInt64), fixed32(UInt32), bytes(Data) }
        var fields: [(number: Int, value: Value)] = []

        init?(_ data: Data) {
            let b = [UInt8](data)
            var i = 0
            func varint() -> UInt64? {
                var r: UInt64 = 0, shift: UInt64 = 0
                while i < b.count, shift < 64 {
                    let c = b[i]; i += 1
                    r |= UInt64(c & 0x7F) << shift
                    if c < 0x80 { return r }
                    shift += 7
                }
                return nil
            }
            while i < b.count {
                guard let key = varint(), key >> 3 > 0 else { return nil }
                let n = Int(key >> 3)
                switch key & 7 {
                case 0: guard let v = varint() else { return nil }; fields.append((n, .varint(v)))
                case 1:
                    guard i + 8 <= b.count else { return nil }
                    fields.append((n, .fixed64(b[i..<i + 8].reversed().reduce(0) { $0 << 8 | UInt64($1) }))); i += 8
                case 2:
                    guard let len = varint(), len <= UInt64(b.count - i) else { return nil }
                    fields.append((n, .bytes(Data(b[i..<i + Int(len)])))); i += Int(len)
                case 5:
                    guard i + 4 <= b.count else { return nil }
                    fields.append((n, .fixed32(b[i..<i + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }))); i += 4
                default: return nil
                }
            }
        }

        var numbers: Set<Int> { Set(fields.map(\.number)) }
        func all(_ n: Int) -> [Value] { fields.filter { $0.number == n }.map(\.value) }
        func message(_ n: Int) -> Message? { all(n).first.flatMap { if case .bytes(let d) = $0 { Message(d) } else { nil } } }
        func messages(_ n: Int) -> [Message?] { all(n).map { if case .bytes(let d) = $0 { Message(d) } else { nil } } }
        func float(_ n: Int) -> Float? { all(n).first.flatMap { if case .fixed32(let v) = $0 { Float(bitPattern: v) } else { nil } } }
        func int(_ n: Int) -> UInt64? { all(n).first.flatMap { if case .varint(let v) = $0 { v } else { nil } } }
        func bytes(_ n: Int) -> Data? { all(n).first.flatMap { if case .bytes(let d) = $0 { d } else { nil } } }
        func fixed64(_ n: Int) -> UInt64? { all(n).first.flatMap { if case .fixed64(let v) = $0 { v } else { nil } } }
        func only(_ known: Set<Int>) -> Bool { numbers.isSubset(of: known) }
    }

    nonisolated private static let unknown = "(rb-unknown)"

    static func translate(_ data: Data, fonts: [CGFont]) -> String? {
        guard let root = Message(data) else { return nil }
        var t = Translator(fonts: fonts)
        if !root.only([1, 2, 4, 5, 15]) {
            t.out.append(unknown) }
        if let res = root.message(15) {
            if !res.only([2, 3, 4]) { t.out.append(unknown) }
            t.clips = res.messages(4)
        } else if !root.all(15).isEmpty { t.out.append(unknown) }
        let layers = root.messages(1)
        guard !layers.isEmpty else { return nil }
        var body = ""
        for layer in layers {
            let (props, contents) = t.layer(layer)
            if !props.isEmpty { t.out.append(unknown) }
            body += contents
        }
        return "(display-list (layer (contents\(body)\(t.out.joined()))))"
    }

    private struct Translator {
        let fonts: [CGFont]
        var clips: [Message?] = []
        var out: [String] = []

        func g(_ v: Float) -> String { String(format: "%g", Double(v)) }
        func g(_ v: Double) -> String { String(format: "%g", v) }

        mutating func layer(_ m: Message?) -> (props: String, contents: String) {
            guard let m, m.only([1, 2, 4, 10]) else { return ("", " " + unknown) }
            var props = ""
            if m.int(10) == 1 { props += " filter-scale" }
            if let s = m.float(4) { props += " (scale \(g(s)))" }
            if let f = m.message(2) {
                guard f.only([3]), let blur = f.message(3), blur.only([1]), let r = blur.float(1) else { return ("", " " + unknown) }
                props += " (filters (blur (radius \(g(r)))))"
            } else if !m.all(2).isEmpty { return ("", " " + unknown) }
            return (props, m.messages(1).map { item($0) }.joined())
        }

        mutating func item(_ m: Message?) -> String {
            guard let m, m.only([1, 2, 4, 5, 6]), (m.all(1).count + m.all(2).count) == 1 else { return " " + unknown }
            var pre = ""
            if let a = m.float(4) { pre += " (alpha \(g(a)))" } else if !m.all(4).isEmpty { pre += " " + Self.unknownOp }
            if let blend = m.int(5) { pre += blend == 1 ? " (blend multiply)" : " " + Self.unknownOp }
            if let clip = m.message(6) {
                let inline = clip.message(2)
                let entry = inline ?? clip.int(1).flatMap { Int(exactly: $0) }.flatMap { $0 < clips.count ? clips[$0] : nil }
                guard clip.only([1, 2]), inline == nil || (clip.int(1) ?? 0) == 0,
                      let e = entry, e.only([1]), let w = e.message(1), w.only([1]), let c = w.message(1)
                else { return " " + unknown }
                pre += " (clip" + draw(c, clip: true) + ")"
            }
            if let d = m.message(1) { return " (draw" + pre + draw(d) + ")" }
            guard let dl = m.message(2), dl.only([1]) else { return " " + unknown }
            let (props, contents) = layer(dl.message(1))
            return " (draw-layer" + pre + " (layer" + props + " (contents" + contents + ")))"
        }

        static let unknownOp = "(rb-unknown)"

        func draw(_ m: Message, clip: Bool = false) -> String {
            guard m.only(clip ? [1, 3] : [1, 2, 3]) else { return " " + Self.unknownOp }
            var s = " (CTM [" + ctm(m.message(3)) + "])"
            guard let shape = m.message(1) else { return s + " " + Self.unknownOp }
            s += self.shape(shape)
            if !clip { s += paint(m.message(2)) }
            return s
        }

        func ctm(_ m: Message?) -> String {
            let v = [m?.float(1) ?? 1, m?.float(2) ?? 0, m?.float(3) ?? 0, m?.float(4) ?? 1, m?.float(5) ?? 0, m?.float(6) ?? 0]
            if let m, !m.only([1, 2, 3, 4, 5, 6]) { return "rb-unknown" }
            return "\(g(v[0])) \(g(v[1])); \(g(v[2])) \(g(v[3])); \(g(v[4])) \(g(v[5]))"
        }

        func rect(_ m: Message?) -> [Float]? {
            guard let m else { return [0, 0, 0, 0] }
            guard m.only([1, 2, 3, 4]) else { return nil }
            return [m.float(1) ?? 0, m.float(2) ?? 0, m.float(3) ?? 0, m.float(4) ?? 0]
        }

        func shape(_ m: Message) -> String {
            guard m.numbers.count == 1 else { return " " + Self.unknownOp }
            if let r = m.message(1) {
                guard r.only([1, 2, 3, 5, 7, 10]), let box = rect(r.message(2)) else { return " " + Self.unknownOp }
                let radius = r.float(3) ?? 0
                switch r.int(1) ?? 0 {
                case 0 where r.only([2]):
                    return " (rect \"\(box.map(g).joined(separator: " "))\")"
                case 3 where r.only([1, 2, 3, 7, 10]) && (r.int(10) ?? 1) == 1:
                    var s = " (corner-radius \"\(g(radius))\") (rect \"\(box.map(g).joined(separator: " "))\")"
                    if let blur = r.float(7) { s += " (blur-radius \"\(g(blur))\")" }
                    return s + (r.int(10) == 1 || r.float(7) != nil ? " (shape-is-alpha \"true\")" : "")
                case 4 where r.only([1, 2, 3]):
                    return " (corner-style \"continuous\") (corner-radius \"\(g(continuous(radius)))\") (rect \"\(box.map(g).joined(separator: " "))\")"
                case 5 where r.only([1, 2, 3, 5]) && box[2] == box[3] && radius * 2 == box[2]:
                    if let stretch = r.float(5) {
                        return " (ellipse \"\(g(box[0])) \(g(box[1])) \(g(box[2] * stretch)) \(g(box[3]))\")"
                    }
                    return " (circle \"\(g(box[0] + radius)) \(g(box[1] + radius))\") (radius \"\(g(radius))\")"
                default:
                    return " " + Self.unknownOp
                }
            }
            if let p = m.message(2) {
                guard p.only([1, 2]), let path = path(p.message(1), p.message(2)) else { return " " + Self.unknownOp }
                return " (path \"\(path)\")"
            }
            if let st = m.message(3) {
                guard st.only([1, 3, 8]), let path = path(st.message(1)) else { return " " + Self.unknownOp }
                var s = " (stroked-path \"\(path)\")"
                if let w = st.float(3) { s += " (line-width \"\(g(w))\")" }
                if let dash = st.bytes(8) {
                    guard let d = floats(dash) else { return " " + Self.unknownOp }
                    s += " (dash \"\(d.map(g).joined(separator: " "))\")"
                }
                return s
            }
            if let glyphs = m.message(5) { return run(glyphs) }
            return " " + Self.unknownOp
        }

        func continuous(_ r: Float) -> Float {
            if #available(iOS 16, *) { return r }
            return r / 1.210625
        }

        func floats(_ d: Data) -> [Float]? {
            guard d.count % 4 == 0 else { return nil }
            let b = [UInt8](d)
            return stride(from: 0, to: b.count, by: 4).map { (i: Int) -> Float in
                let lo = UInt32(b[i]) | UInt32(b[i + 1]) << 8
                let hi = UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
                return Float(bitPattern: lo | hi)
            }
        }

        func path(_ m: Message?, _ transform: Message? = nil) -> String? {
            guard let m, m.only([1, 2, 3]), m.all(1).isEmpty != m.all(3).isEmpty,
                  let ops = m.bytes(3) ?? m.bytes(1).map({ Data($0.map { $0 & 0x3F }) }) else { return nil }
            var v = m.bytes(2).flatMap(floats) ?? []
            if let transform {
                guard transform.only([1, 2, 3, 4, 5, 6]), !ops.contains(7), v.count % 2 == 0 else { return nil }
                let t = CGAffineTransform(a: CGFloat(transform.float(1) ?? 1), b: CGFloat(transform.float(2) ?? 0),
                                          c: CGFloat(transform.float(3) ?? 0), d: CGFloat(transform.float(4) ?? 1),
                                          tx: CGFloat(transform.float(5) ?? 0), ty: CGFloat(transform.float(6) ?? 0))
                for k in stride(from: 0, to: v.count, by: 2) {
                    let q = CGPoint(x: CGFloat(v[k]), y: CGFloat(v[k + 1])).applying(t)
                    (v[k], v[k + 1]) = (Float(q.x), Float(q.y))
                }
            }
            var i = 0, parts: [String] = []
            for op in ops {
                let (n, name): (Int, String)
                switch op {
                case 0: (n, name) = (2, "m")
                case 1: (n, name) = (2, "l")
                case 2: (n, name) = (4, "q")
                case 3: (n, name) = (6, "c")
                case 4: (n, name) = (0, "h")
                case 7: (n, name) = (4, "e")
                default: return nil
                }
                guard i + n <= v.count else { return nil }
                parts.append((v[i..<i + n].map(g) + [name]).joined(separator: " "))
                i += n
            }
            guard i == v.count else { return nil }
            return parts.joined(separator: " ")
        }

        func run(_ m: Message) -> String {
            guard m.only([1, 2, 3]), let f = m.message(1), f.only([1, 2]),
                  let fi = f.bytes(2).flatMap({ Int(String(decoding: $0, as: UTF8.self)) }) ?? f.int(1).flatMap({ Int(exactly: $0) }), fi >= 0, fi < fonts.count
            else { return " " + Self.unknownOp }
            let font = fonts[fi]
            var names: [String] = [], positions: [String] = []
            for glyph in m.messages(2) {
                guard let glyph, glyph.only([1, 2, 3]), let id = glyph.int(1), id <= UInt64(UInt16.max) else { return " " + Self.unknownOp }
                let name = font.name(for: CGGlyph(id)).map { $0 as String } ?? "gid\(id)"
                names.append("\\" + name)
                positions.append("\(g(glyph.float(2) ?? 0)) \(g(glyph.float(3) ?? 0))")
            }
            var s = " (font \"name(\(font.postScriptName.map { $0 as String } ?? "?"))\")"
            s += " (glyphs \"\(names.joined(separator: " "))\") (positions \"\(positions.joined(separator: " "))\")"
            if let style = m.int(3) { s += " (rendering-style \"\(style)\")" }
            return s
        }

        static func half(_ bits: UInt16) -> Float { Float(Float16(bitPattern: bits)) }
        func rgba(_ v: UInt64) -> [Float] { (0..<4).map { Self.half(UInt16(truncatingIfNeeded: v >> (16 * UInt64($0)))) } }
        func rgb(_ c: [Float]) -> String {
            c[3] == 1 ? "rgb(\(g(c[0])), \(g(c[1])), \(g(c[2])))" : "rgba(\(g(c[0])), \(g(c[1])), \(g(c[2])), \(g(c[3])))"
        }

        func paint(_ m: Message?) -> String {
            guard let m, m.numbers.count == 1 else { return " " + Self.unknownOp }
            if let c = m.message(1) {
                guard c.only([1, 2]) else { return " " + Self.unknownOp }
                return " (color \"\(rgb(c.fixed64(1).map(rgba) ?? [0, 0, 0, 1]))\")"
            }
            if let gr = m.message(2) {
                guard gr.only([1, 4, 7, 8, 10]), let stops = gr.bytes(1), stops.count % 8 == 0, !stops.isEmpty else { return " " + Self.unknownOp }
                let b = [UInt8](stops)
                let colours = stride(from: 0, to: b.count, by: 8).map { (i: Int) -> String in
                    let c: [Float] = (0..<4).map { (k: Int) -> Float in
                        let lo = UInt16(b[i + 2 * k]), hi = UInt16(b[i + 2 * k + 1])
                        return Self.half(lo | hi << 8)
                    }
                    return rgb(c)
                }.joined(separator: " ")
                func point(_ n: Int) -> String? {
                    guard let p = gr.message(n) else { return "0 0" }
                    return p.only([1, 2]) ? "\(g(p.float(1) ?? 0)) \(g(p.float(2) ?? 0))" : nil
                }
                guard let start = point(7), let end = point(8) else { return " " + Self.unknownOp }
                switch gr.int(4) ?? 0 {
                case 0 where gr.only([1, 7, 8]):
                    return " (start-point \"\(start)\") (end-point \"\(end)\") (axial-gradient \"\(colours)\")"
                case 1 where gr.only([1, 4, 7, 10]):
                    return " (start-center \"\(start)\") (start-radius \"0\") (end-radius \"\(g(gr.float(10) ?? 0))\") (radial-gradient \"\(colours)\")"
                case 2 where gr.only([1, 4, 7]):
                    return " (center \"\(start)\") (angle \"0\") (conic-gradient \"\(colours)\")"
                default:
                    return " " + Self.unknownOp
                }
            }
            if m.message(3) != nil { return " (image \"rb\")" }
            return " " + Self.unknownOp
        }
    }
}
