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
@_spi(Engine) @_spi(Plugin) import ReplayRecorder

@available(iOS 15, *)
struct PrivacyRegion {
    var rect: CGRect
    var blocked: Bool
    var mapper: Bool
    var owns: Bool
    var text: TextPrivacy?
    var image: ImagePrivacy?
    var kind: TextKind?
    var mapperNode: Int?
    var opens = 1

    @MainActor init?(_ marker: ReplayMarkerView, rect: CGRect) {
        self.rect = rect
        blocked = marker.replayBlocked
        mapper = marker.replayMapper != nil
        owns = mapper && marker.ownsSubtree
        text = marker.replayTextPrivacy ?? (marker.replayMasked ? .maskAll : nil)
        image = marker.replayImagePrivacy
        kind = marker.replayInputMark?.kind
        if !blocked, !mapper, text == nil, image == nil, kind == nil { return nil }
    }

    mutating func merge(_ other: PrivacyRegion) {
        blocked = blocked || other.blocked
        mapper = mapper || other.mapper
        owns = owns || other.owns
        text = strictest(text, other.text)
        image = strictest(image, other.image)
        kind = TextKind.stricter(kind, other.kind)
        mapperNode = mapperNode ?? other.mapperNode
        opens += other.opens
    }
}

@available(iOS 15, *)
struct ItemPrivacy {
    var text: TextPrivacy?
    var image: ImagePrivacy?
    var kind: TextKind?

    @MainActor func context(_ ctx: MapperContext) -> MapperContext {
        let c = text == nil && image == nil ? ctx : ctx.overriding(text: text, image: image)
        return kind == nil ? c : c.tightening(kind: kind)
    }
}

@available(iOS 15, *)
extension DisplayListWalk {

    func privacy(_ box: CGRect, _ s: State) -> ItemPrivacy? {
        guard var p = PrivacyRegion.privacy(regions, box, text: ctx.textLevel, image: ctx.imageLevel) else { return nil }
        if rumTagged.contains(where: { $0.intersects(box) }) { p.text = .maskAll }
        if s.masked { p.text = .maskAll; p.image = .maskAll }
        return p
    }

    mutating func registerMarker(_ view: UIView, box: CGRect, clip: CGRect?, placed: Bool, depth: Int) {
        guard let marker = ReplayMarkerView.of(view) else { return }
        if marker.isEnd { return closeScope() }
        let rect = clip?.intersection(box) ?? box
        guard !rect.isEmpty, var region = PrivacyRegion(marker, rect: rect) else { return scopes.append((nil, depth)) }
        if placed, region.mapper { region.mapperNode = out.count - 1 }
        guard let i = PrivacyRegion.openIndex(rect, in: regions) else {
            regions.append(region)
            return scopes.append((regions.count - 1, depth))
        }
        if let node = regions[i].mapperNode { tighten(node, by: region) }
        regions[i].merge(region)
        scopes.append((i, depth))
    }

    mutating func closeScope() {
        if let i = scopes.popLast()?.region { regions[i].opens -= 1 }
    }

    private mutating func tighten(_ node: Int, by r: PrivacyRegion) {
        guard case .subview(let view, var state) = out[node] else { return }
        state.blocked = state.blocked || r.blocked
        if let t = r.text { state.textOverride = strictest(state.textOverride ?? ctx.textLevel, t) }
        if let i = r.image { state.imageOverride = strictest(state.imageOverride ?? ctx.imageLevel, i) }
        state.kindFloor = TextKind.stricter(state.kindFloor, r.kind)
        out[node] = .subview(view, state)
    }
}

@available(iOS 15, *)
extension PrivacyRegion {
    static func privacy(_ regions: [PrivacyRegion], _ box: CGRect, text: TextPrivacy, image: ImagePrivacy) -> ItemPrivacy? {
        var p = ItemPrivacy()
        let centre = CGPoint(x: box.midX, y: box.midY)
        for r in regions {
            let open = r.opens > 0
            guard open || !r.rect.intersection(box).isEmpty else { continue }
            let inside = r.rect.contains(centre)
            if r.blocked || (r.owns && (open || inside)) { return nil }
            p.kind = TextKind.stricter(p.kind, r.kind)
            if let t = r.text { p.text = open && inside ? t : strictest(p.text ?? text, t) }
            if let i = r.image { p.image = open && inside ? i : strictest(p.image ?? image, i) }
        }
        return p
    }

    static func openIndex(_ rect: CGRect, in regions: [PrivacyRegion]) -> Int? {
        regions.lastIndex { $0.opens > 0 && same($0.rect, rect) }
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
}

extension SubviewState {
    static var consumed: SubviewState { SubviewState(clip: .null) }
}

func strictest<T: CaseIterable & Equatable>(_ a: T?, _ b: T?) -> T? {
    guard let a, let b else { return a ?? b }
    let all = Array(T.allCases)
    return (all.firstIndex(of: a) ?? 0) >= (all.firstIndex(of: b) ?? 0) ? a : b
}

extension MapperContext {
    var textLevel: TextPrivacy { isTextMasked(.static) ? .maskAll : isTextMasked(.input) ? .maskAllInputs : .sensitiveInputsOnly }
    var imageLevel: ImagePrivacy { maskImage(isLarge: false) ? .maskAll : maskImage(isLarge: true) ? .maskLargeOnly : .maskNone }
}
