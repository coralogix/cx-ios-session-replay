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

final class TabBarMapper: WireframeMapper {
    let viewType: UIView.Type = UITabBar.self
    var stopsTraversal: Bool { true }

    private struct IconKey: Hashable {
        let image: ObjectIdentifier
        let tint: String
    }
    private var iconCache: [IconKey: (image: UIImage, hash: String)] = [:]

    private var stabilizer = GeometryStabilizer()
    private weak var stabilizedBar: UITabBar?
    private var stabilizedGeometry: (bar: CGRect, chrome: CGRect)?

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let tabBar = view as? UITabBar else { return [] }
        let items = tabBar.items ?? []
        let traits = (tabBar.window ?? tabBar).traitCollection

        let controls = dedupOverlapping(
            Self.visibleControls(of: tabBar).sorted {
                $0.convert($0.bounds, to: tabBar).minX < $1.convert($1.bounds, to: tabBar).minX
            }, in: tabBar)
        let controlFrames = controls.map { $0.convert($0.bounds, to: tabBar) }
        let geometry = Self.chromeGeometry(
            controls: controlFrames,
            container: containerFrame(of: controls, in: tabBar),
            bar: tabBar.bounds)

        let coordinated = (bar: tabBar.bounds, chrome: geometry.frame)
        if stabilizedBar !== tabBar || stabilizedGeometry == nil || stabilizedGeometry! != coordinated {
            stabilizedBar = tabBar
            stabilizedGeometry = coordinated
            stabilizer = GeometryStabilizer()
        }

        var out: [Wireframe] = [.shape(ShapeWireframe(
            id: ctx.id(for: "chrome"),
            x: ctx.x + geometry.frame.minX, y: ctx.y + geometry.frame.minY,
            width: geometry.frame.width, height: geometry.frame.height,
            backgroundColor: UIColor.systemBackground
                .resolvedColor(with: traits).withAlphaComponent(0.85).replayHexRGBA,
            cornerRadius: geometry.floating ? Double(geometry.frame.height) / 2 : nil,
            material: geometry.floating ? "elevated-blur" : "blur"
        ))]

        let paired: [UIControl]? = controls.count == items.count && !items.isEmpty ? controls : nil
        let slots: [CGRect] = paired != nil ? controlFrames : evenSlots(in: geometry.frame, count: items.count)

        if geometry.floating, paired != nil, let selected = items.firstIndex(where: { tabBar.selectedItem === $0 }) {
            let pill = stabilizer.stabilize("pill\(selected)", controlFrames[selected])
            out.append(.shape(ShapeWireframe(
                id: ctx.id(for: "pill"),
                x: ctx.x + pill.minX, y: ctx.y + pill.minY, width: pill.width, height: pill.height,
                backgroundColor: UIColor.systemFill.resolvedColor(with: traits).replayHexRGBA,
                cornerRadius: Double(pill.height) / 2
            )))
        }

        for (index, item) in items.enumerated() {
            let slot = slots[index]
            let selected = tabBar.selectedItem === item
            let color = (selected ? (tabBar.tintColor ?? .systemBlue) : .secondaryLabel)
                .resolvedColor(with: traits)

            let observed = paired.map { Self.contentFrames(in: $0[index], to: tabBar) }

            if let image = item.image {
                let box = stabilizer.stabilize("item\(index)-icon", observed?.icon
                    ?? CGRect(x: slot.midX - 12, y: slot.minY + 6, width: 24, height: 24))
                if ctx.maskImage(isLarge: false) {
                    out.append(.image(ImageWireframe(
                        id: ctx.id(for: "item\(index)-icon"),
                        x: ctx.x + box.minX, y: ctx.y + box.minY, width: box.width, height: box.height,
                        masked: true
                    )))
                } else if let hash = iconHash(image, tint: color, ctx) {
                    out.append(.image(ImageWireframe(
                        id: ctx.id(for: "item\(index)-icon"),
                        x: ctx.x + box.minX, y: ctx.y + box.minY, width: box.width, height: box.height,
                        resourceId: hash, mimeType: "image/png", scaleType: "contain"
                    )))
                }
            }
            if let title = item.title, !title.isEmpty {
                let box = stabilizer.stabilize("item\(index)-label", observed?.label
                    ?? CGRect(x: slot.minX, y: slot.maxY - 16, width: slot.width, height: 12))
                out.append(.text(TextWireframe(
                    id: ctx.id(for: "item\(index)-label"),
                    x: ctx.x + box.minX, y: ctx.y + box.minY, width: box.width, height: box.height,
                    text: ctx.maskText(title, kind: .static),
                    textColor: color.replayHexRGBA,
                    textSize: 10, textAlign: "center", verticalAlign: "center",
                    masked: ctx.isTextMasked(.static) ? true : nil
                )))
            }
        }
        return out
    }

    static func contentFrames(in control: UIView, to target: UIView) -> (icon: CGRect?, label: CGRect?) {
        var icon: CGRect?
        var label: CGRect?
        func walk(_ view: UIView) {
            for sub in view.subviews where !sub.isHidden && sub.alpha >= 0.02 {
                if icon == nil, sub is UIImageView {
                    icon = sub.convert(sub.bounds, to: target)
                } else if label == nil, sub is UILabel {
                    label = sub.convert(sub.bounds, to: target)
                } else {
                    walk(sub)
                }
            }
        }
        walk(control)
        return (icon, label)
    }

    static func chromeGeometry(controls: [CGRect], container: CGRect?, bar: CGRect)
        -> (frame: CGRect, floating: Bool) {
        guard !controls.isEmpty, let container, container.width < bar.width * 0.9 else {
            return (bar, false)
        }
        return (container, true)
    }

    static func visibleControls(of root: UIView) -> [UIControl] {
        var out: [UIControl] = []
        func walk(_ view: UIView) {
            for sub in view.subviews where !sub.isHidden && sub.alpha >= 0.02 {
                if let control = sub as? UIControl { out.append(control) } else { walk(sub) }
            }
        }
        walk(root)
        return out
    }

    private func dedupOverlapping(_ controls: [UIControl], in bar: UITabBar) -> [UIControl] {
        var kept: [(control: UIControl, frame: CGRect)] = []
        for control in controls {
            let frame = control.convert(control.bounds, to: bar)
            if !kept.contains(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }) {
                kept.append((control, frame))
            }
        }
        return kept.map(\.control)
    }

    private func containerFrame(of controls: [UIControl], in bar: UITabBar) -> CGRect? {
        guard let first = controls.first else { return nil }
        var candidate: UIView? = first.superview
        while let current = candidate, current !== bar {
            if controls.allSatisfy({ $0.isDescendant(of: current) }) {
                return current.convert(current.bounds, to: bar)
            }
            candidate = current.superview
        }
        return nil
    }

    private func evenSlots(in frame: CGRect, count: Int) -> [CGRect] {
        guard count > 0 else { return [] }
        let width = frame.width / CGFloat(count)
        return (0..<count).map {
            CGRect(x: frame.minX + CGFloat($0) * width, y: frame.minY, width: width, height: frame.height)
        }
    }

    private func iconHash(_ image: UIImage, tint: UIColor, _ ctx: MapperContext) -> String? {
        let key = IconKey(image: ObjectIdentifier(image), tint: tint.replayHexRGBA)
        if let cached = iconCache[key] { return cached.hash }
        let bytes = UIGraphicsImageRenderer(size: image.size, format: image.imageRendererFormat).image { _ in
            image.withTintColor(tint).draw(in: CGRect(origin: .zero, size: image.size))
        }.pngData()
        guard let bytes else { return nil }
        let hash = md5Hex(bytes)
        ctx.resources.write(hash: hash, mimeType: "image/png", bytes: bytes)
        iconCache[key] = (image, hash)
        return hash
    }
}

private func md5Hex(_ data: Data) -> String {
    Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
