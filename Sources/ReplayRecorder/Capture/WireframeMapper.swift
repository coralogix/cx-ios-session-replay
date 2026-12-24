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

@_spi(Engine) @MainActor
public protocol WireframeMapper {
    var viewType: UIView.Type { get }

    func matches(_ view: UIView) -> Bool

    var stopsTraversal: Bool { get }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe]

    func mapNodes(_ view: UIView, _ ctx: MapperContext) -> [MappedNode]
}

@_spi(Engine) public enum MappedNode {
    case wireframe(Wireframe)
    case subview(UIView, SubviewState)
}

@_spi(Engine) public struct SubviewState {
    public var clip: CGRect?
    public var alpha: Double
    public var textOverride: TextPrivacy?
    public var imageOverride: ImagePrivacy?
    public var kindFloor: TextKind?
    public var blocked: Bool

    public init(clip: CGRect? = nil, alpha: Double = 1, textOverride: TextPrivacy? = nil,
                imageOverride: ImagePrivacy? = nil, kindFloor: TextKind? = nil, blocked: Bool = false) {
        self.clip = clip; self.alpha = alpha; self.textOverride = textOverride
        self.imageOverride = imageOverride; self.kindFloor = kindFloor; self.blocked = blocked
    }
}

@_spi(Engine) @MainActor
public protocol ReplayEngine: AnyObject {
    func makeMappers(config: RecorderConfig) -> [WireframeMapper]
    func platformViewFloors(in host: UIView) -> [(view: UIView, text: TextPrivacy?, kind: TextKind?)]
}

@_spi(Engine) extension ReplayEngine {
    public func platformViewFloors(in host: UIView) -> [(view: UIView, text: TextPrivacy?, kind: TextKind?)] { [] }
}

@_spi(Engine) extension WireframeMapper {
    public func matches(_ view: UIView) -> Bool { view.isKind(of: viewType) }
    public var stopsTraversal: Bool { false }
    public func mapNodes(_ view: UIView, _ ctx: MapperContext) -> [MappedNode] { map(view, ctx).map(MappedNode.wireframe) }
}

func className(_ cls: AnyClass) -> String { _typeName(cls, qualified: false) }
