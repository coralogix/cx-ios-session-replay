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

enum ViewTraverser {

    @MainActor
    static func wireframes(
        of root: UIView,
        registry: MapperRegistry = .default,
        masker: ContentMasker = NoOpMasker(),
        resources: ResourceSink = NoOpResourceSink()
    ) -> [Wireframe] {
        var out: [Wireframe] = []

        let viewport = CGRect(x: 0, y: 0, width: root.bounds.width, height: root.bounds.height)
        var placed = Set<ObjectIdentifier>()
        let maskTag = registry.maskTagName?().flatMap { $0.isEmpty ? nil : $0 }
        func isTagged(_ view: UIView) -> Bool { view.hasRumMaskTag(maskTag) }

        func scratch(_ body: () -> Void) -> [Wireframe] {
            let saved = out
            out = []
            body()
            let collected = out
            out = saved
            return collected
        }

        func visit(
            _ view: UIView, clip: CGRect?, inheritedAlpha: CGFloat, fades: [CAGradientLayer],
            textOverride: TextPrivacy?, imageOverride: ImagePrivacy?, kindFloor: TextKind?,
            inOptionContext: Bool, blocked: Bool = false, placing: Bool = false, tagged: Bool = false
        ) {
            guard clip != nil else { return }
            if !placing, placed.contains(ObjectIdentifier(view)) { return }
            let alpha = inheritedAlpha * view.alpha
            guard !view.isHidden, alpha >= minVisibleAlpha else { return }

            let frame = view.convert(view.bounds, to: root)
            let visible = clip.flatMap { overlap(frame, $0) }

            if view.replayBlocked || blocked {
                if let clip, let visible {
                    let stamp = clipStamp(visible: visible, frame: frame)
                    out.append(.placeholder(PlaceholderWireframe(
                        id: WireframeIds.resolveId(view, slot: WireframeIds.content),
                        x: Double(frame.origin.x), y: Double(frame.origin.y),
                        width: Double(frame.size.width), height: Double(frame.size.height),
                        label: MapperContext.blockedLabel, masked: true))
                        .withClip(stamp)
                        .withOpacity(alpha < 0.999 ? Double(alpha) : nil))
                }
                return
            }

            let ownText = view.replayTextPrivacy ?? (view.replayMasked ? .maskAll : nil)
            let ownImage = view.replayImagePrivacy
            let taggedHere = tagged || isTagged(view)
            let effText = taggedHere ? .maskAll : ownText ?? textOverride
            let effImage = ownImage ?? imageOverride

            let mark = view.replayInputMark
            let selfFloor = TextKind.stricter(kindFloor, mark?.kind)
            let childFloor = TextKind.stricter(kindFloor,
                                                mark.flatMap { $0.inheritedByChildren ? $0.kind : nil })

            let optionHere = inOptionContext || OptionSelectorDetector.isOptionSelector(view)
            let floorHere = TextKind.stricter(selfFloor, optionHere ? .option : nil)

            let mapper = registry.mapper(for: view)
            let repointed = masker.overriding(text: effText, image: effImage).tighteningTextKind(toAtLeast: floorHere)
            let ownMasker = taggedHere ? repointed.lockingTextAtMaskAll() : repointed
            var childClip = view.clipsToBounds ? clip.flatMap { overlap(frame, $0) } : clip
            if let mask = alphaMask(view) { childClip = childClip.flatMap { overlap(view.convert(mask, to: root), $0) } }

            func walkSelf() {
                if let clip, let visible {
                    let ctx = MapperContext(
                        x: Double(frame.origin.x), y: Double(frame.origin.y),
                        width: Double(frame.size.width), height: Double(frame.size.height),
                        masker: ownMasker,
                        resources: resources,
                        resolveId: { WireframeIds.resolveId(view, slot: $0) },
                        backgroundReader: registry.backgroundReader,
                        encoder: registry.encoder,
                        blockedRects: registry.blockedRects,
                        maskTagName: maskTag
                    )
                    let stamp = clipStamp(visible: visible, frame: frame)
                    for node in mapper.mapNodes(view, ctx) {
                        let wireframe: Wireframe
                        switch node {
                        case .wireframe(let w):
                            wireframe = w
                        case .subview(let sub, let state):
                            guard placed.insert(ObjectIdentifier(sub)).inserted else { continue }
                            var subClip = childClip
                            if let extra = state.clip { subClip = subClip.flatMap { overlap($0, extra) } }
                            visit(sub, clip: subClip, inheritedAlpha: alpha * between(view, sub) * CGFloat(state.alpha),
                                  fades: fades,
                                  textOverride: state.textOverride ?? effText,
                                  imageOverride: state.imageOverride ?? effImage,
                                  kindFloor: TextKind.stricter(childFloor, state.kindFloor),
                                  inOptionContext: optionHere, blocked: state.blocked, placing: true, tagged: taggedHere)
                            continue
                        }
                        let box = CGRect(x: wireframe.x, y: wireframe.y,
                                         width: wireframe.width, height: wireframe.height)
                        let faded = fades.reduce(Double(alpha)) {
                            $0 * fadeAlpha($1, at: CGPoint(x: box.midX, y: box.midY), root: root)
                        }
                        guard faded >= 0.02 else { continue }
                        let opacity: Double? = faded < 0.999 ? faded : nil
                        let wfStamp: Clip?
                        if frame.contains(box) {
                            wfStamp = stamp
                        } else {
                            let bound = view.clipsToBounds ? visible : clip
                            wfStamp = bound.contains(box) ? nil : Clip(
                                x: Double(bound.origin.x), y: Double(bound.origin.y),
                                width: Double(bound.size.width), height: Double(bound.size.height)
                            )
                        }
                        guard let clipped = wireframe.intersectingClip(wfStamp) else { continue }
                        out.append(clipped.withOpacity(wireframe.opacity.map { $0 * (opacity ?? 1) } ?? opacity))
                    }
                }

                guard !mapper.stopsTraversal else { return }
                let sublayers = view.layer.sublayers ?? []
                let masks = sublayers.indices.filter { isDestInMask(sublayers[$0]) }
                for subview in view.subviews {
                    var childFades = fades
                    if !masks.isEmpty, let index = sublayers.firstIndex(where: { $0 === subview.layer }) {
                        childFades += masks.filter { $0 > index }.compactMap { sublayers[$0] as? CAGradientLayer }
                    }
                    visit(subview, clip: childClip, inheritedAlpha: alpha, fades: childFades,
                          textOverride: effText, imageOverride: effImage, kindFloor: childFloor,
                          inOptionContext: optionHere, tagged: taggedHere)
                }
            }

            if registry.checkableReader?(view) == true, ownMasker.isTextMasked(kind: .input) {
                out += checkableNeutralized(scratch { walkSelf() }, control: view)
            } else if isCalendarDayCell(view), ownMasker.isTextMasked(kind: .option) {
                out += calendarNeutral(scratch { walkSelf() }, cell: view)
            } else {
                walkSelf()
            }
        }

        visit(root, clip: viewport, inheritedAlpha: 1, fades: [], textOverride: nil, imageOverride: nil,
              kindFloor: nil, inOptionContext: false)
        return out
    }

    @MainActor
    private static func checkableNeutralized(_ wireframes: [Wireframe], control: UIView) -> [Wireframe] {
        let isText: (Wireframe) -> Bool = { if case .text = $0 { return true } else { return false } }
        guard let index = wireframes.firstIndex(where: { !isText($0) }) else { return wireframes }
        let first = wireframes[index]
        var radius: Double?, radii: [Double]?, opacity: Double?
        switch first {
        case .shape(let w): radius = w.cornerRadius; radii = w.cornerRadii; opacity = w.opacity
        case .image(let w): radius = w.cornerRadius; opacity = w.opacity
        case .text(let w): opacity = w.opacity
        case .placeholder(let w): opacity = w.opacity
        case .foreignSlot(let w): opacity = w.opacity
        }
        var neutral = ShapeWireframe(
            id: WireframeIds.resolveId(control, slot: WireframeIds.indicator),
            x: first.x, y: first.y, width: first.width, height: first.height,
            backgroundColor: nil, cornerRadius: radius, cornerRadii: radii,
            border: Border(width: 1,
                           color: UIColor.secondaryLabel.resolvedColor(with: control.traitCollection).replayHexRGBA),
            masked: true, clip: first.clip)
        neutral.opacity = opacity
        return Array(wireframes[..<index]) + [.shape(neutral)] + wireframes[(index + 1)...].filter(isText)
    }

    private static func isCalendarDayCell(_ view: UIView) -> Bool {
        guard #available(iOS 16.0, *), view is UICollectionViewCell else { return false }
        var ancestor = view.superview
        while let current = ancestor {
            if current is UICalendarView { return true }
            ancestor = current.superview
        }
        return false
    }

    private static func calendarNeutral(_ wireframes: [Wireframe], cell: UIView) -> [Wireframe] {
        let label = UIColor.label.resolvedColor(with: cell.traitCollection).replayHexRGBA
        return wireframes.compactMap { wireframe in
            guard case .text(var text) = wireframe else { return nil }
            text.textColor = label
            text.fontWeight = nil
            return .text(text)
        }
    }

    private static func isDestInMask(_ layer: CALayer) -> Bool {
        guard let gradient = layer as? CAGradientLayer, let filter = gradient.compositingFilter else { return false }
        return String(describing: filter).contains("destIn")
    }

    private static func fadeAlpha(_ g: CAGradientLayer, at point: CGPoint, root: UIView) -> Double {
        let alphas = (g.colors ?? []).compactMap { color -> Double? in
            CFGetTypeID(color as CFTypeRef) == CGColor.typeID ? Double((color as! CGColor).alpha) : nil
        }
        guard let first = alphas.first else { return 1 }
        let stops = g.locations?.map(\.doubleValue)
            ?? alphas.indices.map { Double($0) / Double(max(alphas.count - 1, 1)) }
        guard stops.count == alphas.count else { return 1 }
        let frame = g.convert(g.bounds, to: root.layer)
        let start = CGPoint(x: frame.minX + g.startPoint.x * frame.width, y: frame.minY + g.startPoint.y * frame.height)
        let end = CGPoint(x: frame.minX + g.endPoint.x * frame.width, y: frame.minY + g.endPoint.y * frame.height)
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let length = dx * dx + dy * dy
        guard length > 0 else { return 1 }
        let t = min(max((Double(point.x - start.x) * dx + Double(point.y - start.y) * dy) / length, 0), 1)
        if t <= stops[0] { return first }
        for i in 1..<stops.count where t <= stops[i] {
            let span = stops[i] - stops[i - 1]
            let f = span > 0 ? (t - stops[i - 1]) / span : 1
            return min(max(alphas[i - 1] + f * (alphas[i] - alphas[i - 1]), 0), 1)
        }
        return min(max(alphas[alphas.count - 1], 0), 1)
    }

    @MainActor
    private static func between(_ view: UIView, _ sub: UIView) -> CGFloat {
        var product: CGFloat = 1
        var layer = sub.layer.superlayer
        while let l = layer, l !== view.layer {
            product *= l.isHidden ? 0 : CGFloat(l.opacity)
            layer = l.superlayer
        }
        return product
    }

    private static func alphaMask(_ view: UIView) -> CGRect? {
        view.layer.sublayers?.first { layer in layer.compositingFilter.map { "\($0)" } == "destIn" && !layer.isHidden }?.frame
    }

    static let minVisibleAlpha: CGFloat = 0.02

    @MainActor
    static func isOnScreen(_ view: UIView) -> Bool {
        guard let window = view.window else { return false }
        var clip = window.bounds
        var alpha: CGFloat = 1
        var current: UIView? = view
        while let v = current {
            guard !v.isHidden else { return false }
            alpha *= v.alpha
            if v !== view {
                if v.clipsToBounds { clip = clip.intersection(v.convert(v.bounds, to: window)) }
                if let mask = alphaMask(v) { clip = clip.intersection(v.convert(mask, to: window)) }
            }
            current = v.superview
        }
        return alpha >= minVisibleAlpha && overlap(view.convert(view.bounds, to: window), clip) != nil
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGRect? {
        let r = a.intersection(b)
        return (r.isNull || r.isEmpty) ? nil : r
    }

    private static func clipStamp(visible: CGRect, frame: CGRect) -> Clip? {
        visible == frame ? nil : Clip(
            x: Double(visible.origin.x), y: Double(visible.origin.y),
            width: Double(visible.size.width), height: Double(visible.size.height)
        )
    }
}
