# Coralogix Session Replay for iOS

## Overview

Session Replay records what your users see and do in your iOS app, so you can watch a session back in
Coralogix next to its RUM data. It does not record video. It records a small, privacy-masked description of
each screen (shapes, text, images and placeholders), and the Coralogix player redraws it.

Session Replay runs on top of the Coralogix RUM SDK. RUM owns the session, the sampling and the upload
settings (domain, public key, application name, proxy); Session Replay follows them. Masking is on by
default: an app that configures nothing records no text and no images.

This page covers UIKit apps. For SwiftUI, also add the [SwiftUI module](Sources/SessionReplaySwiftUI/README.md).

## Requirements

| What | Version |
|---|---|
| iOS | iOS 15 or later |
| Coralogix RUM SDK | `cx-ios-sdk` 3.0.0 or later |
| Package manager | Swift Package Manager (there is no CocoaPods distribution) |
| Xcode | Xcode 16 or later (Swift 6 tools) |

## Install

Add both packages in Xcode (**File > Add Package Dependencies**), or in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/coralogix/cx-ios-sdk", from: "3.0.0"),
    .package(url: "https://github.com/coralogix/cx-ios-session-replay", from: "0.1.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "Coralogix", package: "cx-ios-sdk"),
        .product(name: "SessionReplay", package: "cx-ios-session-replay"),
    ]),
]
```

## Set up

Initialize RUM, then install Session Replay, when your app launches:

```swift
import Coralogix
import SessionReplay
import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var coralogixRum: CoralogixRum?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let options = CoralogixExporterOptions(coralogixDomain: .US1,
                                               environment: "production",
                                               application: "MyApp",
                                               version: "1.0",
                                               publicKey: "<public-key>")
        coralogixRum = CoralogixRum(options: options)

        SessionReplay.install()
        return true
    }
}
```

That is the whole required integration. `install()` can come before or after RUM's initialization:
recording starts once RUM has a session. Session Replay sends no screen names of its own: the RUM views of
the session name the screens.

## Configuration

Pass a `SessionReplayConfig` to `install(config:)`. Every parameter is optional:

| Parameter | Default | What it does |
|---|---|---|
| `privacy` | `PrivacyConfig()` | What to mask. The default is the strictest. See [Privacy and masking](#privacy-and-masking). |
| `sampleRate` | `100` | Percent of the sessions RUM keeps that also get a replay, from 0 to 100. |
| `startRecordingImmediately` | `true` | `false` installs Session Replay but waits for `startRecording()`. |
| `customMappers` | `[]` | Your own `ReplayViewMapper`s. See [Custom mappers](#custom-mappers). |

```swift
SessionReplay.install(config: SessionReplayConfig(
    privacy: PrivacyConfig(text: .maskAllInputs, image: .maskLargeOnly),
    sampleRate: 20
))
```

**Sampling.** `sampleRate` applies on top of RUM's own session sample rate. With RUM at 50 % and
`sampleRate: 50`, 25 % of all sessions get a replay. The decision is made once per RUM session.

**Changing the configuration.** The configuration is fixed at `install(config:)`. To change it, call
`SessionReplay.uninstall()`, then `install(config:)` again.

**Uploads** go to the Coralogix domain RUM is configured with. When RUM has a `proxyUrl`, uploads go through
your proxy too, and your proxy forwards them unchanged.

## Privacy and masking

`PrivacyConfig` sets three levels for the whole app:

```swift
PrivacyConfig(
    text: .maskAll,    // TextPrivacy: .sensitiveInputsOnly, .maskAllInputs or .maskAll
    image: .maskAll,   // ImagePrivacy: .maskNone, .maskLargeOnly or .maskAll
    touch: .hide       // TouchPrivacy: .show or .hide
)
```

The values above are the defaults.

| Text level | Static text | Inputs | Sensitive inputs |
|---|---|---|---|
| `.sensitiveInputsOnly` | shown | shown | masked |
| `.maskAllInputs` | shown | masked | masked |
| `.maskAll` (default) | masked | masked | masked |

Sensitive inputs are secure text fields, fields with an email, phone or name-and-phone keyboard, and fields
whose content type is a password, one-time code, email, phone number, card number or address. No level and no override ever shows a sensitive input.
`.maskLargeOnly` masks images that are 100 pt or larger on either side and keeps small ones such as icons.
In UIKit, an image with a scale of 1, such as a downloaded one made with `UIImage(data:)`, is measured in screen
pixels: on a 3x screen it is masked from 300 pixels, so a smaller photo is recorded.
`.show` records taps and swipes; `.hide` records none.

### Per-view overrides

Mark a view from code. A mark applies to the view and everything inside it, and the nearest mark wins:

```swift
accountCard.replayBlocked = true                         // one "Blocked" box; touches inside are dropped
balanceRow.replayMasked = true                           // mask the text; images follow the config
inviteForm.replayTextPrivacy = .sensitiveInputsOnly      // this area's text level; nil = inherit
avatar.replayImagePrivacy = .maskNone                    // this area's image level; nil = inherit
volumeLabel.replayMarkAsInput()                          // treat this text as an input value
ibanLabel.replayMarkAsSensitiveInput()                   // masked at every level
recycledLabel.replayClearInputMark()                     // remove an input mark, for example on cell reuse
```

- `replayBlocked` hides the whole view. `replayMasked` hides its text only.
- `replayMarkAsInput(inheritedByChildren: true)` and `replayMarkAsSensitiveInput(inheritedByChildren: true)`
  can only make masking stricter. Pass `inheritedByChildren: false` to mark the view alone.
- When two marks apply, a block wins, then a text or image level, then `replayMasked`, then the configuration.

**Shared with RUM.** Wherever Session Replay masks or blocks text, RUM's tap events mask that text too, whether
or not the session is recorded. At the default text level (`.maskAll`) that is every view in the app. Loosen
`PrivacyConfig.text` or set `replayTextPrivacy` on an area to let RUM report tap text there. A view with a
custom mapper is always masked in RUM's tap events.

A view you mask through RUM (`view.cxMask = true`) stays masked in the replay, and no replay mark inside it can
show that text again. RUM may mask a little more than the replay, for example a view you loosen while the app runs.

WebViews are not recorded in this release; they appear as a placeholder.

## Recording control

| Call | What it does |
|---|---|
| `SessionReplay.startRecording()` | Allows recording. With `startRecordingImmediately: false`, recording starts once you call it and RUM has a session. |
| `SessionReplay.stopRecording()` | Pauses recording and sends what is buffered. Session Replay stays installed. |
| `SessionReplay.isRecording()` | `true` while a replay is being recorded: installed, started, RUM's session active, and this session sampled in. |
| `SessionReplay.isInstalled()` | `true` between `install(config:)` and `uninstall()`. |
| `SessionReplay.screenshot()` | Captures the current screen once, with the same masking, and returns its id, or `nil` when Session Replay is not installed or RUM has no active session. Works while recording is paused or the session is sampled out. |
| `SessionReplay.uninstall()` | Stops Session Replay and removes it. |

## Content Session Replay cannot read

Session Replay records the standard views: text, images, buttons, inputs and the other UIKit controls. For
content it cannot read, the replay shows this instead:

| Content | What the replay shows |
|---|---|
| A custom view that draws its own content (in `draw(_:)`, with Core Graphics, or with a chart library) | Only the view's background: an empty box in its background color and corners, or nothing when it has no background. What it draws is not recorded. |
| An image in a `UIImageView`, including an SVG your app turned into a `UIImage` | An image. Image privacy masks it like any other image. |
| A Lottie animation | A box labelled "Lottie". |
| Metal, OpenGL and video views | A box labelled with the view's class name. |

Text drawn inside any of these is never recorded as text: it is dropped, or it is part of an image and image
privacy decides. To show more, describe the view yourself with a [custom mapper](#custom-mappers).

## Custom mappers

Describe a custom view with a `ReplayViewMapper` and register it in `customMappers`:

```swift
import SessionReplay
import UIKit

struct GaugeMapper: ReplayViewMapper {
    var viewType: UIView.Type { GaugeView.self }

    func map(_ view: UIView, into ctx: ReplayMapperContext) {
        guard let gauge = view as? GaugeView else { return }
        ctx.shape(bounds: ctx.bounds, color: .darkGray, cornerRadius: 12)
        ctx.text(bounds: ReplayBounds(x: 12, y: 8, width: ctx.bounds.width - 24, height: 20),
                 text: gauge.label, kind: .static)
        ctx.text(bounds: ReplayBounds(x: 12, y: 32, width: ctx.bounds.width - 24, height: 24),
                 text: gauge.reading, kind: .sensitiveInput)
    }
}

SessionReplay.install(config: SessionReplayConfig(customMappers: [GaugeMapper()]))
```

- `ctx` is the `ReplayMapperContext` that `map` receives. `ctx.bounds` is the view's own rectangle: `(0, 0)` at
  its top-left, plus the view's width and height, in points. Place your shapes and text inside it.
- The builder has `shape(bounds:color:cornerRadius:)`, `text(bounds:text:kind:color:size:)`,
  `image(bounds:image:)` and `placeholder(bounds:label:)`. Pass text as cleartext with a `ReplayTextKind`
  (`.static`, `.input`, `.sensitiveInput` or `.option`); Session Replay masks it with your privacy settings.
  Pick the stricter kind when in doubt.
- Do not draw sensitive text into a `UIImage` you pass to `image`: Session Replay can only mask the whole image.
- A mapper describes the whole view by default. Add `var ownsSubtree: Bool { false }` to also record the
  view's children.
- `map` runs on the main thread during capture, so keep it short.

## Known limitations

- Sessions that RUM holds until an error are not recorded, even after the error.
- The status bar is not recorded. The keyboard, the share sheet and the file picker appear as placeholders.
- Gradients replay as one color, shadows are dropped, and rotated views replay upright.
- Screen transitions are not animated.
- The player draws text with browser fonts, so a long line can wrap at a different word than on the device.
- If your app also gets libwebp from a CocoaPods dependency (for example `SDWebImageWebPCoder`), keep the
  Xcode build setting **Dead Code Stripping** at its default, Yes. With it set to No, the app fails to link
  with duplicate libwebp symbols.
