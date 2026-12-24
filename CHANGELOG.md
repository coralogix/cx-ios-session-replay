# Changelog - Coralogix iOS Session Replay

## 0.1.0 (2026-12-20)

### 🚀 Features
- First release of Session Replay for iOS: it records the app's screen in a session, so you can watch the session in Coralogix. Add the `SessionReplay` product from the Swift Package Manager package.
- Works with the Coralogix RUM iOS SDK 3.0.0 or later: replay takes the session, the upload settings and the sampling decision from RUM, and never starts RUM itself. `install()` may come before or after RUM starts.
- Records UIKit screens, with touches, and sends them in the same session as the RUM data. SwiftUI screens and modifiers need the separate `SessionReplaySwiftUI` product from the same package.
- `sampleRate` (0 to 100) in `SessionReplayConfig` is rolled once per RUM session id, and a reinstall keeps the first roll.
- `startRecording()` and `stopRecording()` control recording. With `startRecordingImmediately: false`, recording starts once the app calls `startRecording()`.
- A session that RUM holds until an error is never recorded, even after its error.
- `screenshot()` sends one screenshot to the session, whatever the recording state. It returns `nil` while RUM's session is not active.
- Privacy: text and images can be masked with `SessionReplayConfig` levels. `replayMasked` hides the text of a view, `replayBlocked` hides the whole view and its touches, and `replayMarkAsInput`, `replayMarkAsSensitiveInput` and `replayClearInputMark` mark input views. `SessionReplaySwiftUI` adds matching SwiftUI modifiers.
- Text masking is shared with RUM: RUM's mask tag (`cxMask`, SwiftUI `.cxMask()`) masks the text in the replay, and replay's mask and block also mask the tap text RUM reports.
- `.replayMapper` and `ReplayViewMapper` record custom views in your own way.
- WebViews appear as a placeholder; their content is not recorded.
- Uploads go through the app's RUM proxy when one is set, and wait for the network when the device is offline.
- The package includes its own privacy manifest, so your app's manifest does not need to declare what replay captures.
