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

struct ReplayMarkerMapper: WireframeMapper {
    let viewType: UIView.Type = ReplayMarkerView.self

    func matches(_ view: UIView) -> Bool { (view as? ReplayMarkerView)?.replayMapper != nil }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        guard let draw = (view as? ReplayMarkerView)?.replayMapper else { return [] }
        let context = ReplayMapperContext(context: ctx)
        draw(context)
        return context.built
    }
}
