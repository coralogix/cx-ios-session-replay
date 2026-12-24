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

struct UploadTarget: Equatable, Sendable {
    let url: URL
    let publicKey: String
    let applicationName: String
}

func uploadTarget(publicKey: String, domain: String, proxyUrl: String?, applicationName: String,
                  badProxy: () -> Void) -> UploadTarget? {
    var base = domain
    if base.hasSuffix("/") { base.removeLast() }
    let direct = base + "/browser/alpha/sessionrecording"
    var url = URL(string: direct)
    if let proxy = proxyUrl, !proxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        if var components = URLComponents(string: proxy), components.scheme != nil, components.host?.isEmpty == false {
            components.queryItems = [URLQueryItem(name: "cxforward", value: direct)]
            url = components.url ?? url
        } else {
            badProxy()
        }
    }
    return url.map { UploadTarget(url: $0, publicKey: publicKey, applicationName: applicationName) }
}

final class UploadTargetBox: @unchecked Sendable {
    private let lock = NSLock()
    private var target: UploadTarget?
    func set(_ t: UploadTarget?) { lock.withLock { target = t } }
    @Sendable func get() -> UploadTarget? { lock.withLock { target } }
}
