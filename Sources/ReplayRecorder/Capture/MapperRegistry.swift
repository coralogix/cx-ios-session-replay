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

struct MapperRegistry {
    let mappers: [WireframeMapper]
    var backgroundReader: (@MainActor (UIView) -> ReplayBackground?)? = nil
    var checkableReader: (@MainActor (UIView) -> Bool)? = nil
    var maskTagName: (@MainActor () -> String?)? = nil
    var encoder = ImageEncoder.inline()
    var blockedRects = ReplayBlockedRects()

    @MainActor
    func mapper(for view: UIView) -> WireframeMapper {
        mappers.first { $0.matches(view) } ?? ShapeMapper()
    }

    static func defaultMappers() -> [WireframeMapper] {
        [
            WebViewMapper(),
            FlutterViewMapper(),
            SvgViewMapper(),
            LottieMapper(),
            SwitchMapper(),
            SegmentedControlMapper(),
            SliderMapper(),
            StepperMapper(),
            ProgressViewMapper(),
            RefreshControlMapper(),
            TabBarMapper(),
            ScrollEdgeEffectMapper(),
            VisualEffectViewMapper(),
            AlertPlatterMapper(),
            BarButtonPlatterMapper(),
            SearchFieldMapper(),
            TextMapper(),
            ImageMapper(),
            RemoteContentMapper(),
            SurfaceViewMapper(),
            ShapeMapper(),
        ]
    }

    static var `default`: MapperRegistry { MapperRegistry(mappers: defaultMappers()) }
}
