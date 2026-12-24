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

import Foundation

extension Wireframe {
    @_spi(Engine) public var clip: Clip? {
        switch self {
        case .shape(let w): return w.clip
        case .text(let w): return w.clip
        case .image(let w): return w.clip
        case .placeholder(let w): return w.clip
        case .foreignSlot(let w): return w.clip
        }
    }

    @_spi(Engine) public var opacity: Double? {
        switch self {
        case .shape(let w): return w.opacity
        case .text(let w): return w.opacity
        case .image(let w): return w.opacity
        case .placeholder(let w): return w.opacity
        case .foreignSlot(let w): return w.opacity
        }
    }

    @_spi(Engine) public func withClip(_ clip: Clip?) -> Wireframe {
        switch self {
        case .shape(var w): w.clip = clip; return .shape(w)
        case .text(var w): w.clip = clip; return .text(w)
        case .image(var w): w.clip = clip; return .image(w)
        case .placeholder(var w): w.clip = clip; return .placeholder(w)
        case .foreignSlot(var w): w.clip = clip; return .foreignSlot(w)
        }
    }

    func intersectingClip(_ stamp: Clip?) -> Wireframe? {
        guard let own = clip, let stamp else { return withClip(clip ?? stamp) }
        let r = CGRect(x: own.x, y: own.y, width: own.width, height: own.height)
            .intersection(CGRect(x: stamp.x, y: stamp.y, width: stamp.width, height: stamp.height))
        guard !r.isNull, !r.isEmpty else { return nil }
        return withClip(Clip(x: Double(r.origin.x), y: Double(r.origin.y),
                             width: Double(r.size.width), height: Double(r.size.height)))
    }

    @_spi(Engine) public func withOpacity(_ opacity: Double?) -> Wireframe {
        guard opacity != nil else { return self }
        switch self {
        case .shape(var w): w.opacity = opacity; return .shape(w)
        case .text(var w): w.opacity = opacity; return .text(w)
        case .image(var w): w.opacity = opacity; return .image(w)
        case .placeholder(var w): w.opacity = opacity; return .placeholder(w)
        case .foreignSlot(var w): w.opacity = opacity; return .foreignSlot(w)
        }
    }

    func offsetBy(dx: Double, dy: Double) -> Wireframe {
        guard dx != 0 || dy != 0 else { return self }
        let shiftedClip = clip.map { Clip(x: $0.x + dx, y: $0.y + dy, width: $0.width, height: $0.height) }
        switch self {
        case .shape(var w): w.x += dx; w.y += dy; w.clip = shiftedClip; return .shape(w)
        case .text(var w): w.x += dx; w.y += dy; w.clip = shiftedClip; return .text(w)
        case .image(var w): w.x += dx; w.y += dy; w.clip = shiftedClip; return .image(w)
        case .placeholder(var w): w.x += dx; w.y += dy; w.clip = shiftedClip; return .placeholder(w)
        case .foreignSlot(var w): w.x += dx; w.y += dy; w.clip = shiftedClip; return .foreignSlot(w)
        }
    }
}
