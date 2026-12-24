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

public extension View {
    /// Replaces this view with a placeholder and records no touches inside it. The UIKit equivalent is `replayBlocked`.
    func replayBlocked(_ isBlocked: Bool = true) -> some View {
        marked { $0.replayBlocked = isBlocked }
    }

    /// Masks all text in this view, except where a view inside it sets another level with `replayTextPrivacy(_:)`. When
    /// both are set on the same view, the stricter one wins. The UIKit equivalent is `replayMasked`.
    func replayMasked(_ isMasked: Bool = true) -> some View {
        marked { $0.replayMasked = isMasked }
    }

    /// Sets the text privacy level for this view. The UIKit equivalent is `replayTextPrivacy`.
    func replayTextPrivacy(_ privacy: TextPrivacy) -> some View {
        marked { $0.replayTextPrivacy = privacy }
    }

    /// Sets the image privacy level for this view. The UIKit equivalent is `replayImagePrivacy`.
    func replayImagePrivacy(_ privacy: ImagePrivacy) -> some View {
        marked { $0.replayImagePrivacy = privacy }
    }

    /// Treats this view's text, and by default that of the views inside it, as a user input. It can only add masking.
    /// The UIKit equivalent is `replayMarkAsInput(inheritedByChildren:)`.
    func replayMarkAsInput(inheritedByChildren: Bool = true) -> some View {
        marked { $0.replayMarkAsInput(inheritedByChildren: inheritedByChildren) }
    }

    /// Treats this view's text as sensitive input, which is always masked.
    /// The UIKit equivalent is `replayMarkAsSensitiveInput(inheritedByChildren:)`.
    func replayMarkAsSensitiveInput(inheritedByChildren: Bool = true) -> some View {
        marked { $0.replayMarkAsSensitiveInput(inheritedByChildren: inheritedByChildren) }
    }

    /// Draws this view in the replay yourself: `map` adds shapes, text and images through the context it receives, in the
    /// view's own coordinates (`context.bounds`). They are masked according to your privacy configuration, and replace
    /// what the view would record. With `ownsSubtree: false` the view is recorded too, on top of what you add.
    /// The UIKit equivalent is a `ReplayViewMapper`.
    func replayMapper(ownsSubtree: Bool = true,
                      _ map: @escaping @MainActor (ReplayMapperContext) -> Void) -> some View {
        marked {
            $0.replayMapper = map
            $0.ownsSubtree = ownsSubtree
        }
    }

    private func marked(_ apply: @escaping @MainActor (ReplayMarkerView) -> Void) -> some View {
        background(ReplayMarker(apply: apply))
            .overlay(ReplayMarker { $0.isEnd = true }.allowsHitTesting(false))
    }
}

@objc(CXSessionReplaySwiftUIEngine)
final class SwiftUIReplayEngine: NSObject, ReplayEngine {
    func makeMappers(config: RecorderConfig) -> [WireframeMapper] { [HostingViewMapper(), ReplayMarkerMapper()] }

    func platformViewFloors(in host: UIView) -> [(view: UIView, text: TextPrivacy?, kind: TextKind?)] {
        guard HostingViewMapper().matches(host) else { return [] }
        guard #available(iOS 15, *), let list = DisplayList.lastList(host) else { return host.subviews.map { ($0, .maskAll, nil) } }
        var regions: [PrivacyRegion] = [], scopes: [(region: Int?, depth: Int)] = []
        var out: [(view: UIView, text: TextPrivacy?, kind: TextKind?)] = []
        var depth = 0
        func scan(_ items: [DisplayList.Item], _ masked: Bool, _ scopeDepth: Int?) {
            depth += 1
            defer {
                while scopes.last?.depth == depth { if let i = scopes.removeLast().region { regions[i].opens -= 1 } }
                depth -= 1
            }
            let scopeDepth = items.count == 1 ? scopeDepth : nil
            for item in items {
                switch item.value {
                case .effect(.properties(let bits), _)?:
                    scan(item.children, masked || bits & DisplayListWalk.sensitiveBit != 0, scopeDepth ?? depth)
                case .effect?: scan(item.children, masked, nil)
                case .content(.platformView(let view?))?:
                    let rect = view.convert(view.bounds, to: host)
                    if let m = ReplayMarkerView.of(view) {
                        if m.isEnd { if let i = scopes.popLast()?.region { regions[i].opens -= 1 }; continue }
                        guard !rect.isEmpty, var region = PrivacyRegion(m, rect: rect) else { scopes.append((nil, scopeDepth ?? depth)); continue }
                        region.owns = region.mapper
                        if let i = PrivacyRegion.openIndex(rect, in: regions) {
                            regions[i].merge(region); scopes.append((i, scopeDepth ?? depth))
                        } else {
                            regions.append(region); scopes.append((regions.count - 1, scopeDepth ?? depth))
                        }
                        continue
                    }
                    let p = PrivacyRegion.privacy(regions, rect, text: .sensitiveInputsOnly, image: .maskNone)
                    let text = masked || p == nil ? .maskAll : p?.text
                    if text != nil || p?.kind != nil { out.append((view, text, p?.kind)) }
                default: break
                }
            }
        }
        scan(DisplayList.items(list), false, nil)
        return out
    }
}

final class ReplayMarkerView: UIView {
    var replayMapper: (@MainActor (ReplayMapperContext) -> Void)?
    var ownsSubtree = true
    var isEnd = false

    static func of(_ view: UIView) -> ReplayMarkerView? {
        ([view] + view.subviews).lazy.compactMap { $0 as? ReplayMarkerView }.first
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }
}

struct ReplayMarker: UIViewRepresentable {
    let apply: @MainActor (ReplayMarkerView) -> Void

    func makeUIView(context: Context) -> ReplayMarkerView {
        let view = ReplayMarkerView()
        apply(view)
        return view
    }

    func updateUIView(_ view: ReplayMarkerView, context: Context) {
        apply(view)
    }
}
