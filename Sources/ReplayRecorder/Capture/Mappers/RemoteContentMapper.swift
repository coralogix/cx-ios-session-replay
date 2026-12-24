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

struct RemoteContentMapper: WireframeMapper {
    let viewType: UIView.Type = UIView.self
    var stopsTraversal: Bool { true }

    private let controllerLabels: [(type: UIViewController.Type, label: String)]
    private let platterClassNames: Set<String>
    private let hostClassNames: Set<String>

    nonisolated init(
        controllerLabels: [(type: UIViewController.Type, label: String)] = RemoteContentMapper.defaultControllerLabels,
        platterClassNames: Set<String> = RemoteContentMapper.previewPlatterClassNames,
        classNames: Set<String> = RemoteContentMapper.remoteContentClassNames
    ) {
        self.controllerLabels = controllerLabels
        self.platterClassNames = platterClassNames
        self.hostClassNames = classNames
    }

    func matches(_ view: UIView) -> Bool {
        remoteLabel(for: view) != nil
    }

    func map(_ view: UIView, _ ctx: MapperContext) -> [Wireframe] {
        [.placeholder(PlaceholderWireframe(
            id: ctx.id(for: WireframeIds.content),
            x: ctx.x, y: ctx.y, width: ctx.width, height: ctx.height,
            label: remoteLabel(for: view) ?? "Remote content"
        ))]
    }

    private func remoteLabel(for view: UIView) -> String? {
        if let controller = view.next as? UIViewController {
            for entry in controllerLabels where controller.isKind(of: entry.type) {
                return entry.label
            }
        }
        let name = className(type(of: view))
        if platterClassNames.contains(name) { return "Preview" }
        if hostClassNames.contains(name) { return "Remote content" }
        return nil
    }

    nonisolated static let defaultControllerLabels: [(type: UIViewController.Type, label: String)] = [
        (UIDocumentPickerViewController.self, "File picker"),
        (UIActivityViewController.self, "Share sheet"),
    ]

    nonisolated static let previewPlatterClassNames: Set<String> = [
        "_UIMorphingPlatterView",
        "_UIContentPlatterView",
    ]

    nonisolated static let remoteContentClassNames: Set<String> = [
        "_UISceneHostingView",
        "DOCRemoteBarButtonTrackingView",
    ]
}
