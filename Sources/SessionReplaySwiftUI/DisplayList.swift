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
import ObjectiveC

@available(iOS 15, *)
@MainActor
enum DisplayList {

    private static let rendererPath: [String] = if #available(iOS 26, *) {
        ["_base", "viewGraph", "renderer"]
    } else if #available(iOS 18.1, *) {
        ["_base", "renderer"]
    } else {
        ["renderer"]
    }

    static func lastList(_ host: UIView) -> Any? { Reflect.field(updater(host), "lastList") }

    static func awaitsFirstRender(_ host: UIView) -> Bool {
        let renderer = rendererPath.reduce(host as Any?) { Reflect.field($0, $1) }
        return renderer != nil && Reflect.has(renderer, "renderer") && Reflect.field(renderer, "renderer") == nil
    }

    static var decodes = 0

    static func items(_ list: Any?) -> [Item] {
        (Reflect.field(list, "items") as? [Any])?.map(Item.init) ?? []
    }

    final class Memo {
        struct Key: Hashable { let path: Int; let version: Int }
        private var last: [Key: Item] = [:], current: [Key: Item] = [:]
        func rotate() { if on { last = current; current = [:] } }

        var on = true

        @MainActor func item(_ item: Item, at path: Int) -> Item {
            guard on, let version = item.version else { return item }
            let key = Key(path: path, version: version)
            let kept = last[key] ?? current[key] ?? item
            current[key] = kept
            return kept
        }
    }

    @MainActor final class Item {
        let raw: Any
        init(_ raw: Any) { self.raw = raw }
        private(set) lazy var frame: CGRect = Reflect.field(raw, "frame") as? CGRect ?? .null
        private(set) lazy var identity: UInt32 = Reflect.path(raw, "identity", "value") as? UInt32 ?? 0
        private(set) lazy var version: Int? = Reflect.path(raw, "version", "value") as? Int
        private(set) lazy var value: Value? = decode()
        private(set) lazy var children: [Item] = {
            guard case .effect(_, let list)? = value else { return [] }
            return DisplayList.items(list)
        }()

        private func decode() -> Value? {
            DisplayList.decodes += 1
            guard let (kind, payload) = Reflect.enumCase(Reflect.field(raw, "value")) else { return nil }
            switch kind {
            case "effect":
                guard let (effect, effectPayload) = Reflect.enumCase(Reflect.index(payload, 0)) else { return nil }
                return .effect(Effect(effect, effectPayload), children: Reflect.index(payload, 1))
            case "content":
                guard let (content, contentPayload) = Reflect.enumCase(Reflect.field(payload, "value")) else { return nil }
                if content == "flattened" { return .effect(.other(content), children: Reflect.index(contentPayload, 0)) }
                return .content(Content(content, contentPayload))
            default:
                return nil
            }
        }
    }

    enum Value {
        case effect(Effect, children: Any?)
        case content(Content)
    }

    @MainActor enum Effect {
        case opacity(Double)
        case clip(Path, radii: [Double]?)
        case transform(CGAffineTransform)
        case platformGroup(() -> UIView?)
        case properties(UInt64)
        case sdfShape([Path])
        case mask(Any?)
        case colorFilter(ColorMatrix)
        case other(String)

        init(_ name: String, _ payload: Any?) {
            switch name {
            case "opacity":
                self = (payload as? Float).map { .opacity(Double($0)) } ?? .other(name)
            case "clip":
                self = (Reflect.index(payload, 0) as? Path).map { .clip($0, radii: ShapeGeometry.cornerRadii($0, eoFill: false)) }
                    ?? .other(name)
            case "transform":
                self = Self.transform(payload) ?? .other(name)
            case "affine":
                self = (payload as? CGAffineTransform).map(Effect.transform) ?? .other(name)
            case "platformGroup":
                let scroll = payload as? UIView
                weak var container = scroll?.subviews.first { "\(type(of: $0))".contains("PlatformGroupContainer") }
                self = .platformGroup { container }
            case "sdfShape":
                let paths = Self.sdfShapes(payload)
                self = paths.isEmpty ? .other(name) : .sdfShape(paths)
            case "mask":
                self = .mask(Reflect.field(payload, "items") != nil ? payload : Reflect.index(payload, 0))
            case "filter" where Reflect.enumCase(payload).map({ $0.name == "blur"
                && Reflect.field($0.payload, "radius") as? CGFloat ?? 1 > 0 }) == true:
                self = .properties(4)
            case "filter":
                self = ColorMatrix(filter: payload).map(Effect.colorFilter) ?? .other(name)
            case "properties":
                self = (Reflect.field(payload, "rawValue") as? any BinaryInteger)
                    .map { .properties(UInt64(truncatingIfNeeded: $0)) } ?? .other(name)
            default:
                self = .other(name)
            }
        }

        private static func sdfShapes(_ payload: Any?) -> [Path] {
            let origin = Reflect.field(payload, "origin") as? CGPoint ?? .zero
            return (Reflect.path(payload, "path", "elements") as? [Any] ?? []).compactMap {
                (Reflect.field($0, "path") as? Path).flatMap { $0.isEmpty ? nil : glassShape($0).offsetBy(dx: origin.x, dy: origin.y) }
            }
        }

        private static func glassShape(_ path: Path) -> Path {
            guard let (kind, stroked) = Reflect.enumCase(Reflect.field(path, "storage")), kind == "stroked",
                  let payload = Reflect.field(stroked, "payload"), "\(type(of: payload))" == "GlassEntryPayload",
                  let base = Reflect.field(stroked, "base") as? Path else { return path }
            return base
        }

        private static func transform(_ payload: Any?) -> Effect? {
            guard let (kind, value) = Reflect.enumCase(payload) else { return nil }
            switch kind {
            case "affine":
                return (value as? CGAffineTransform).map(Effect.transform)
            case "rotation":
                guard let angle = Reflect.field(value, "angle") as? Angle else { return nil }
                let anchor = Reflect.field(value, "anchor") as? CGPoint ?? .zero
                return .transform(CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
                    .concatenating(CGAffineTransform(rotationAngle: angle.radians))
                    .concatenating(CGAffineTransform(translationX: anchor.x, y: anchor.y)))
            default:
                return nil
            }
        }
    }

    @MainActor enum Content {
        case color(ResolvedColor?)
        case shape(Path?, paint: Any?, fit: ShapeGeometry.Fit?, eoFill: Bool)
        case text(TextLeaf?)
        case interpolated
        case drawing(Drawing?)
        case platformView(UIView?)
        case image(Bitmap?)
        case other(String)

        init(_ name: String, _ payload: Any?) {
            switch name {
            case "color": self = .color(ResolvedColor.read(Reflect.path(payload, "color", "base")) ?? ResolvedColor.read(payload))
            case "shape":
                let path = Reflect.index(payload, 0) as? Path
                let fill = Reflect.index(payload, 2) as? FillStyle ?? FillStyle()
                self = .shape(path, paint: Reflect.field(Reflect.index(payload, 1), "paint"),
                              fit: path.flatMap { ShapeGeometry.fit($0, eoFill: fill.isEOFilled) }, eoFill: fill.isEOFilled)
            case "text": self = .text(TextLeaf(payload))
            case "drawing" where Reflect.index(payload, 0).map({ "\(type(of: $0))" }) == "RBInterpolatedDisplayListContents":
                self = .interpolated
            case "interpolate": self = .interpolated
            case "drawing": self = .drawing(Drawing(payload))
            case "platformView": self = .platformView(Reflect.field(payload, "platformView") as? UIView)
            case "image": self = .image(DisplayList.bitmap(payload))
            default: self = .other(name)
            }
        }
    }

    static func shapeKind(_ path: Path) -> (kind: String, radii: [Double]?) {
        guard let (kind, payload) = Reflect.enumCase(Reflect.field(path, "storage")) else { return ("?", nil) }
        guard kind == "roundedRect" else { return (kind, nil) }
        if let size = Reflect.field(payload, "cornerSize") as? CGSize {
            return (kind, Array(repeating: Double(min(size.width, size.height)), count: 4))
        }
        guard let (form, value) = Reflect.enumCase(Reflect.field(payload, "radii")) else { return (kind, nil) }
        switch form {
        case "uniform":
            return (kind, (value as? CGFloat).map { Array(repeating: Double($0), count: 4) })
        case "elliptic":
            guard let w = Reflect.index(value, 0) as? CGFloat, let h = Reflect.index(value, 1) as? CGFloat else { return (kind, nil) }
            return (kind, Array(repeating: Double(min(w, h)), count: 4))
        case "uneven":
            let radii = (0..<4).compactMap { (Reflect.index(value, $0) as? Float).map(Double.init) }
            return (kind, radii.count == 4 ? radii : nil)
        default:
            return (kind, nil)
        }
    }

    static func groupContainer(_ host: UIView, identity: UInt32) -> UIView? {
        let cache = HostCache.of(host)
        if let hit = cache.groups[identity]?.view, hit.isDescendant(of: host) { return hit }
        guard identity != 0, let map = Reflect.path(updater(host), "viewCache", "map") else { return nil }
        for entry in Mirror(reflecting: map).children {
            guard Reflect.path(Reflect.index(entry.value, 0), "id", "identity", "value") as? UInt32 == identity,
                  let container = Reflect.field(Reflect.index(entry.value, 1), "container") as? UIView else { continue }
            cache.groups[identity] = WeakView(view: container)
            return container
        }
        return nil
    }

    private static func updater(_ host: UIView) -> AnyObject? {
        let cache = HostCache.of(host)
        if let hit = cache.updater { return hit }
        let renderer = rendererPath.reduce(host as Any?) { Reflect.field($0, $1) }
        guard let updater = Reflect.field(renderer, "renderer"), type(of: updater) is AnyClass else { return nil }
        cache.updater = updater as AnyObject
        return cache.updater
    }

    static func memo(_ host: UIView) -> Memo { HostCache.of(host).memo }

    private struct WeakView { weak var view: UIView? }

    private final class HostCache {
        weak var updater: AnyObject?
        var groups: [UInt32: WeakView] = [:]
        let memo = Memo()

        private nonisolated(unsafe) static let key = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

        static func of(_ host: UIView) -> HostCache {
            if let hit = objc_getAssociatedObject(host, key) as? HostCache { return hit }
            let cache = HostCache()
            objc_setAssociatedObject(host, key, cache, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return cache
        }
    }
}
