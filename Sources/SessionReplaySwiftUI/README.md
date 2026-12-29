# Coralogix Session Replay for SwiftUI

## Overview

This module records SwiftUI screens with Coralogix Session Replay. It works next to the
[Session Replay SDK for iOS](../../README.md): everything on that page (the RUM requirement, `install()`, the
configuration, sampling, recording control and screenshots) applies unchanged. This page covers only what
is specific to SwiftUI.

There is no extra call. When the `SessionReplaySwiftUI` product is linked into your app, `install()` finds it
and records every SwiftUI screen, wherever it is hosted: a SwiftUI `App`, a `UIHostingController` in a UIKit
screen, or `UIHostingConfiguration` cells. A UIKit view inside SwiftUI (`UIViewRepresentable`) is recorded at
its real place between the SwiftUI content around it, so mixed apps replay as one screen.

## Requirements

| What | Version |
|---|---|
| iOS | iOS 15 or later |
| Coralogix RUM SDK | `cx-ios-sdk` 3.0.0 or later |
| Package manager | Swift Package Manager (there is no CocoaPods distribution) |
| Xcode | Xcode 16 or later (Swift 6 tools) |

## Install

Add both packages, and link both Session Replay products:

```swift
dependencies: [
    .package(url: "https://github.com/coralogix/cx-ios-sdk", from: "3.0.0"),
    .package(url: "https://github.com/coralogix/cx-ios-session-replay", from: "0.1.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "Coralogix", package: "cx-ios-sdk"),
        .product(name: "SessionReplay", package: "cx-ios-session-replay"),
        .product(name: "SessionReplaySwiftUI", package: "cx-ios-session-replay"),
    ]),
]
```

In Xcode, add the package and tick both `SessionReplay` and `SessionReplaySwiftUI`.

If your build links static archives without `-ObjC` (some Bazel or Tuist setups), add `-ObjC` to
**Other Linker Flags** so the SwiftUI module is linked. Without it, SwiftUI screens replay as empty boxes.

## Set up

Initialize RUM, then install Session Replay, once, before the first frame:

```swift
import Coralogix
import SessionReplay
import SwiftUI

@main
struct MyApp: App {
    private let coralogixRum: CoralogixRum

    init() {
        let options = CoralogixExporterOptions(coralogixDomain: .US1,
                                               environment: "production",
                                               application: "MyApp",
                                               version: "1.0",
                                               publicKey: "<public-key>")
        coralogixRum = CoralogixRum(options: options)
        SessionReplay.install()
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}
```

Import `SessionReplaySwiftUI` only in the files that use its modifiers.

RUM does not name SwiftUI screens by itself. To see screen names in the session, add RUM's `.trackCXView(name:)`
modifier to each screen:

```swift
import Coralogix
import SwiftUI

struct CheckoutScreen: View {
    var body: some View {
        Text("Checkout")
            .trackCXView(name: "Checkout")
    }
}
```

## Configuration

The configuration is the core SDK's `SessionReplayConfig`: see [Configuration](../../README.md#configuration).
Its privacy levels apply to SwiftUI content as to UIKit views, with one difference: `.maskLargeOnly` measures an
image in points at the image's own scale. An image with a scale of 1, such as a downloaded one made with
`UIImage(data:)`, is masked from 100 pixels on every screen.

## Privacy and masking

`PrivacyConfig(text: .maskAll, image: .maskAll, touch: .hide)` is the default, and the loosest text level
still masks sensitive inputs. The `TextPrivacy`, `ImagePrivacy` and `TouchPrivacy` levels are described in
[Privacy and masking](../../README.md#privacy-and-masking).

| SwiftUI content | Treated as |
|---|---|
| `Text`, `Label` and button titles, toolbar text | static text |
| `TextField`, `TextEditor`, a `.searchable` value | input |
| `SecureField`, a field with an email, phone or name-and-phone `.keyboardType`, and a field whose `.textContentType` is a password, one-time code, email, phone number, card number or address | sensitive input |
| `Picker` and `DatePicker` wheel rows | input |

### Per-view modifiers

Each modifier applies to the view and its content:

```swift
import SessionReplaySwiftUI

AccountCard()
    .replayBlocked()                          // one "Blocked" box; touches inside are dropped
BalanceRow()
    .replayMasked()                           // mask the text; images follow the config
InviteForm()
    .replayTextPrivacy(.sensitiveInputsOnly)  // this view's text level
ProfileRow()
    .replayImagePrivacy(.maskAll)             // this view's image level
Text("\(cacheSize) MB")
    .replayMarkAsInput()                      // treat this text as an input value
Text(accountNumber)
    .replayMarkAsSensitiveInput()             // masked at every level
```

- `.replayBlocked(_:)` and `.replayMasked(_:)` take a flag (default `true`), so `.replayBlocked(post.isPrivate)`
  follows your state. `false` does not unmask anything.
- `.replayMarkAsInput(inheritedByChildren:)` and `.replayMarkAsSensitiveInput(inheritedByChildren:)` can only
  make masking stricter.
- A stricter mark holds for all of the view's content. A looser level reaches only content inside the view's
  frame. Chained marks on one view merge, and the strictest wins for each dimension.
- A mark on a `List`, `Form` or `ScrollView` reaches every row.
- Put a modifier outside `.drawingGroup()`, shader effects and views you render with `ImageRenderer`. Inside
  them SwiftUI draws its "unsupported" sign instead.

**SwiftUI's own privacy tools are honored.** `.privacySensitive()` masks text and images at every level
(iOS 16 and later), `.redacted(reason: .placeholder)` replays as grey bars, and a view blurred with
`.blur(radius:)` is masked. On iOS 15, `.privacySensitive()` cannot be seen: if you support iOS 15 and loosen
text privacy, also add `.replayTextPrivacy(.maskAll)` to those views.

**Shared with RUM.** Wherever Session Replay masks or blocks text, RUM's tap events mask that text too, whether
or not the session is recorded. A view you mask through RUM (`.cxMask()`) stays masked in the replay, and no
replay modifier inside it can show that text again. RUM may mask a little more than the replay, for example a view you loosen while the app runs.
A view with `.replayMapper` is always masked in RUM's tap events, with or without `ownsSubtree`.

**Controls.** Toggles and sliders replay in one neutral form when masked, so their state is hidden.
SwiftUI-drawn controls (`.toggleStyle(.button)`, `Gauge`, your own styles) show their state through their
shapes and colors; wrap them in `.replayBlocked()` when the state is private.

WebViews are not recorded in this release; they appear as a placeholder.

## Recording control

Use the core SDK's calls: `SessionReplay.startRecording()`, `stopRecording()`, `isRecording()`,
`screenshot()` and `uninstall()`. See [Recording control](../../README.md#recording-control).

## Content Session Replay cannot read

Session Replay records the standard SwiftUI views: text, images, shapes, controls and lists. For content it
cannot read, the replay shows this instead:

| Content | What the replay shows |
|---|---|
| A `Canvas` with no text | One image. Image privacy masks it: at the default level (`.maskAll`), and under `.maskLargeOnly` when the drawn area is 100 pt or larger on either side. |
| A `Canvas` with text, made only of up to 16 solid shapes | The shapes, plus the text as real text that text privacy masks. When image privacy masks, the shapes become one masked box with the text on top. |
| A `Canvas` with text that also draws anything else (a line, a path, a gradient, an image, or more than 16 shapes) | A box labelled "drawing", with the text on top. Text privacy masks the text. |
| Any other drawing Session Replay cannot read | A box labelled "drawing". |
| A Lottie animation | A box labelled "Lottie". |
| A UIKit view in a `UIViewRepresentable` | Recorded by the UIKit rules. See [Content Session Replay cannot read](../../README.md#content-session-replay-cannot-read) for UIKit. |

To show more, describe the view yourself with a [custom mapper](#custom-mappers).

## Custom mappers

Describe a SwiftUI view that Session Replay cannot read (a `Canvas`, a chart) with `.replayMapper`:

```swift
SpendingChart(data: data)
    .replayMapper { ctx in
        let b = ctx.bounds
        ctx.shape(bounds: b, color: .systemIndigo, cornerRadius: 12)
        ctx.text(bounds: ReplayBounds(x: 12, y: 8, width: b.width - 24, height: 20),
                 text: "Spending", kind: .static, color: .white, size: 15)
        ctx.text(bounds: ReplayBounds(x: 12, y: 32, width: b.width - 24, height: 24),
                 text: totalText, kind: .sensitiveInput, color: .white, size: 20)
        ctx.placeholder(bounds: ReplayBounds(x: 12, y: 64, width: b.width - 24, height: b.height - 76),
                        label: "Chart")
    }
```

- `ctx` is the `ReplayMapperContext` the closure receives, the same builder a UIKit mapper gets: `shape`,
  `text`, `image` and `placeholder`. `ctx.bounds` is the view's own rectangle: `(0, 0)` at its top-left, plus
  the view's width and height, in points. Place your shapes and text inside it.
- Pass text as cleartext with a `ReplayTextKind`; Session Replay masks it with your privacy settings.
- By default your description replaces the view's content. With `.replayMapper(ownsSubtree: false) { … }`
  the view's content is kept, drawn over yours.
- Privacy modifiers chained on the same view apply to what you describe.
- The closure runs on the main thread during capture, so keep it short and never let it crash.

For your own UIKit view types, including those wrapped in a `UIViewRepresentable`, register a
`ReplayViewMapper` in `SessionReplayConfig.customMappers`, as described in
[Custom mappers](../../README.md#custom-mappers).

## Known limitations

- Sessions that RUM holds until an error are not recorded, even after the error.
- Gradients replay as their first color, shadows are dropped, and rotated views replay upright.
- One text style per `Text`, and custom fonts are not replayed.
- Text drawn on materials, glass or a `Canvas` in a script other than Latin, Greek or Cyrillic, and emoji,
  replay as a placeholder.
- `Map` replays blank. Swift Charts and `VideoPlayer` are not tested.
- In the graphical `DatePicker`, the selected-day circle stays visible when masked.
- If your app also gets libwebp from a CocoaPods dependency (for example `SDWebImageWebPCoder`), keep the
  Xcode build setting **Dead Code Stripping** at its default, Yes. With it set to No, the app fails to link
  with duplicate libwebp symbols.
