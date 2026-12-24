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
struct DisplayListWalk {
    let host: UIView
    let ctx: MapperContext
    private let base: CGAffineTransform
    private let viewport: CGRect
    var out: [MappedNode] = []
    private var used: [String: Int] = [:]
    private(set) var mapping = State()
    var regions: [PrivacyRegion] = []
    var scopes: [(region: Int?, depth: Int)] = []
    private var depth = 0
    let rumTagged: [CGRect]
    private(set) var blockedTouch: [CGRect] = []
    static let sensitiveBit: UInt64 = 4

    struct State {
        var transform = CGAffineTransform.identity
        var clip: CGRect?
        var opacity = 1.0
        var key = ""
        var path = 0
        var masked = false
        var roundedClip: RoundedClip?
        var textColor: String?
        var filters: [ColorMatrix] = []
        var scopeDepth: Int?
    }

    private let memo: DisplayList.Memo

    init(host: UIView, ctx: MapperContext) {
        self.host = host
        self.ctx = ctx
        func scale(_ onScreen: Double, _ size: CGFloat) -> CGFloat {
            size > 0 && abs(CGFloat(onScreen) - size) > 0.001 ? CGFloat(onScreen) / size : 1
        }
        base = CGAffineTransform(scaleX: scale(ctx.width, host.bounds.width), y: scale(ctx.height, host.bounds.height))
        var screen = host.clippedByAncestors(host.window.map { host.convert($0.bounds, from: $0) } ?? host.bounds)
        if screen.isNull { screen = .zero }
        viewport = [screen.minX, screen.minY, screen.width, screen.height].allSatisfy(\.isFinite) ? screen.applying(base) : .infinite
        TextMemory.of(host).rotate()
        memo = DisplayList.memo(host)
        memo.rotate()
        func tagged(_ v: UIView) -> [CGRect] {
            (v.hasRumMaskTag(ctx.maskTagName) ? [v.convert(v.bounds, to: host)] : []) + v.subviews.flatMap(tagged)
        }
        rumTagged = ctx.maskTagName == nil ? [] : host.subviews.flatMap(tagged).map { [base] in $0.applying(base) }
    }

    mutating func walk(_ list: Any?) { walk(list, State(transform: base)) }

    mutating func walk(_ list: Any?, _ state: State) { walk(DisplayList.items(list), state) }

    private mutating func walk(_ items: [DisplayList.Item], _ state: State) {
        depth += 1
        defer {
            while scopes.last?.depth == depth { closeScope() }
            depth -= 1
        }
        var seen = Set<UInt32>()
        var state = state
        if items.count != 1 { state.scopeDepth = nil }
        for (index, item) in items.enumerated() {
            let id = item.identity
            let position = id != 0 && seen.insert(id).inserted ? Int(id) &+ (1 << 40) : index
            let path = state.path &* 1_000_003 &+ position &+ 1
            visit(memo.item(item, at: path), index, path, state)
        }
    }

    private mutating func visit(_ item: DisplayList.Item, _ index: Int, _ path: Int, _ s: State) {
        let frame = item.frame
        let box = frame.applying(s.transform)
        if !box.isEmpty, !box.intersects(s.clip?.intersection(viewport) ?? viewport) { return }
        let identity = item.identity
        let key = identity != 0 ? "\(identity)" : "\(s.key)/\(index)"
        let local = CGAffineTransform(translationX: frame.minX, y: frame.minY).concatenating(s.transform)

        switch item.value {
        case .effect(let effect, let children)?:
            var c = s
            c.key = key
            c.path = path
            c.transform = local
            c.scopeDepth = nil
            switch effect {
            case .opacity(let opacity):
                c.opacity *= opacity
                if c.opacity < 0.02 { return }
            case .clip(let path, let radii):
                let clip = Self.intersect(s.clip, path.boundingRect.applying(local))
                if clip.isEmpty { return }
                c.clip = clip
                c.roundedClip = roundedClip(path, radii, local) ?? s.roundedClip
            case .sdfShape(let paths):
                for path in paths where privacy(path.boundingRect.applying(local), s) != nil {
                    place(glass(path, local: local, slot: slot(key + ":mat"), ctx), s)
                }
            case .mask(let list):
                if Self.maskGlyphs(list) != nil {
                    c.textColor = Self.firstPaintHex(children)
                    c.path = ~path
                    walk(list, c)
                    return
                }
            case .transform(let matrix):
                c.transform = matrix.concatenating(local)
            case .platformGroup(let own):
                guard let container = DisplayList.groupContainer(host, identity: identity) ?? own(), container.isDescendant(of: host)
                else { break }
                c.transform = Self.map(container, to: host).concatenating(base)
                var view: UIView? = container
                while let v = view, v !== host {
                    if v.clipsToBounds { c.clip = Self.intersect(c.clip, v.convert(v.bounds, to: host).applying(base)) }
                    view = v.superview
                }
                if c.clip?.isEmpty == true { return }
            case .properties(let bits):
                if bits & Self.sensitiveBit != 0 { c.masked = true }
                c.scopeDepth = s.scopeDepth ?? depth
            case .colorFilter(let matrix):
                c.filters.append(matrix)
            case .other:
                break
            }
            walk(item.children, c)

        case .content(let content)?:
            guard !box.isEmpty else { return }
            let privacy = privacy(box, s)
            if case .platformView(let view?) = content {
                out.append(.subview(view, privacy.map { SubviewState(
                    clip: s.clip.map(toRoot), textOverride: $0.text, imageOverride: $0.image, kindFloor: $0.kind) } ?? .consumed))
                registerMarker(view, box: box, clip: s.clip, placed: privacy != nil, depth: s.scopeDepth ?? depth)
                if privacy != nil, let marker = ReplayMarkerView.of(view), marker.replayBlocked, marker.window == nil {
                    let r = toRoot(box)
                    place([.placeholder(PlaceholderWireframe(id: ctx.id(for: slot(key)), x: r.minX, y: r.minY, width: r.width,
                                                             height: r.height, label: MapperContext.blockedLabel, masked: true))], s)
                    blockedTouch.append((s.clip?.intersection(box) ?? box).applying(base.inverted()))
                }
                return
            }
            guard let c = privacy?.context(ctx) else { return }
            mapping = s
            place(map(content, box: toRoot(box), local: local, slot: slot(key), c), s)

        case nil:
            return
        }
    }

    private mutating func place(_ wireframes: [Wireframe], _ s: State) {
        for wireframe in wireframes.map({ adjusted($0, s) }) {
            let clip = s.clip.map(toRoot).flatMap { $0.contains(Self.box(wireframe)) ? nil : $0 }
            let stamped = wireframe
                .withClip(clip.map { Clip(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) })
                .withOpacity(s.opacity < 0.999 ? s.opacity : nil)
            if Self.isFinite(stamped) { out.append(.wireframe(stamped)) }
        }
    }

    func toRoot(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: ctx.x, dy: ctx.y) }

    private mutating func slot(_ key: String) -> String {
        let seen = used[key, default: 0]
        used[key] = seen + 1
        return "sw:" + (seen == 0 ? key : "\(key)#\(seen)")
    }

    private static func intersect(_ clip: CGRect?, _ rect: CGRect) -> CGRect { clip?.intersection(rect) ?? rect }

    static func map(_ view: UIView, to host: UIView) -> CGAffineTransform {
        let o = view.convert(CGPoint.zero, to: host)
        let x = view.convert(CGPoint(x: 1, y: 0), to: host), y = view.convert(CGPoint(x: 0, y: 1), to: host)
        let m = CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y)
        let identity = abs(m.a - 1) < 0.001 && abs(m.d - 1) < 0.001 && abs(m.b) < 0.001 && abs(m.c) < 0.001
        return identity ? CGAffineTransform(translationX: o.x, y: o.y) : m
    }

    static func box(_ w: Wireframe) -> CGRect {
        func rect(_ p: some WireframePrimitive) -> CGRect { CGRect(x: p.x, y: p.y, width: p.width, height: p.height) }
        switch w {
        case .shape(let p): return rect(p)
        case .text(let p): return rect(p)
        case .image(let p): return rect(p)
        case .placeholder(let p): return rect(p)
        case .foreignSlot(let p): return rect(p)
        }
    }

    static func isFinite(_ w: Wireframe) -> Bool {
        let b = box(w), c = w.clip
        let finite = { (v: Double?) in v?.isFinite ?? true }
        guard b.origin.x.isFinite, b.origin.y.isFinite, b.size.width.isFinite, b.size.height.isFinite, finite(w.opacity),
              finite(c?.x), finite(c?.y), finite(c?.width), finite(c?.height) else { return false }
        switch w {
        case .shape(let s): return finite(s.cornerRadius) && finite(s.border?.width) && (s.cornerRadii ?? []).allSatisfy(\.isFinite)
        case .text(let t): return finite(t.textSize)
        case .image(let i): return finite(i.cornerRadius)
        case .placeholder, .foreignSlot: return true
        }
    }
}

extension UIView {
    func clippedByAncestors(_ rect: CGRect) -> CGRect {
        var rect = rect
        var ancestor = superview
        while let view = ancestor {
            if view.clipsToBounds { rect = rect.intersection(convert(view.bounds, from: view)) }
            ancestor = view.superview
        }
        return rect
    }
}
