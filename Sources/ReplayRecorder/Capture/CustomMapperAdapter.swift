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

struct CustomMapperAdapter: WireframeMapper {
    private nonisolated(unsafe) let delegate: ReplayViewMapper

    nonisolated init(_ delegate: ReplayViewMapper) { self.delegate = delegate }

    var viewType: UIView.Type { delegate.viewType }

    func matches(_ view: UIView) -> Bool { delegate.matches(view) }

    var stopsTraversal: Bool { delegate.ownsSubtree }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        let builder = ReplayMapperContext(context: ctx)
        delegate.map(view, into: builder)
        return builder.built
    }
}
