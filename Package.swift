// swift-tools-version: 6.0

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

import PackageDescription

let rum: Target.Dependency = .product(name: "Coralogix", package: "cx-ios-sdk")

let package = Package(
    name: "CoralogixSessionReplay",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(name: "SessionReplay", targets: ["SessionReplay"]),
        .library(name: "SessionReplaySwiftUI", targets: ["SessionReplaySwiftUI"]),
        .library(name: "ReplayRecorder", targets: ["ReplayRecorder"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.6.0"),
        .package(url: "https://github.com/coralogix/cx-ios-sdk", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "ReplayRecorder",
            dependencies: [.product(name: "libwebp", package: "libwebp-Xcode")],
            path: "Sources/ReplayRecorder",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .target(
            name: "SessionReplay",
            dependencies: ["ReplayRecorder", rum],
            path: "Sources/SessionReplay"
        ),
        .target(
            name: "SessionReplaySwiftUI",
            dependencies: ["ReplayRecorder"],
            path: "Sources/SessionReplaySwiftUI",
            exclude: ["README.md"]
        ),
    ]
)
