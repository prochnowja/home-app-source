# Home App

A smart home app for iPhone and iPad, built on HomeKit with SwiftUI. It shows every room as a card with its lights, climate, cameras and media, edits scenes and automations, and suggests automations from how a room is used. There's no server, no analytics and no third-party SDK in the app.

This is a snapshot of the source for reading and trying out. Development happens elsewhere, so there's no history here.

## Try it without any HomeKit devices

You need Xcode 27.3 and an iOS or iPadOS 27.3 simulator.

1. Open `Home App.xcodeproj` and pick a simulator.
2. In **Product › Scheme › Edit Scheme › Run › Arguments**, turn on `-sampleHome`.
3. Run.

The app opens a made-up home. Nothing in it is a real room, person or reading. To go straight to one room, add `-room "Living Room"`. Other `-sample…` arguments, used for tests and screenshots, are read where each screen is made.

## Run it on a device

Create `Local.xcconfig` beside this README. Git ignores it.

```
DEVELOPMENT_TEAM = ABCDE12345
BUNDLE_PREFIX = com.yourname
```

The app's bundle ID becomes `com.yourname.HomeApp`. Its entitlements ask for:

| Entitlement | Used for | Without it |
|---|---|---|
| HomeKit | everything outside the sample home | required |
| iCloud and push | syncing usage between your own devices | remove them from `HomeApp/HomeApp.entitlements`; usage doesn't sync |
| Private Cloud Compute | writing automations from a description | remove it from `HomeApp/HomeApp.entitlements` (and `Config/Mac.entitlements` for the Mac), then turn off **Private Cloud** in Settings to use the on-device model |

Without the sample home, the app controls the real accessories in your home.

## Tests

```sh
xcodebuild test -project "Home App.xcodeproj" -scheme HomeApp -destination 'platform=iOS Simulator,name=<your simulator>'
```

## What's where

| Folder | Holds |
|---|---|
| `HomeApp/Home` | HomeKit, usage recording and sync, and the sample home |
| `HomeApp/Model` | the logic behind each screen, in plain values |
| `HomeApp/Rooms` | the Rooms overview and the Usage tab |
| `HomeApp/Room` | one room, its device popovers and its automations |
| `HomeApp/LightMatch` | matching lights' colors with the camera |
| `HomeAppTests` | unit tests |
| `Tools/UsageRecorder` | optional: records usage on a Mac that stays on |
| `Tools/MediaBridge` | optional: shows what Apple TVs and HomePods are playing, through a Mac |

Codes in comments, such as `F50` or `18b`, are the names of work items in the original project.

## License

Free for personal and other noncommercial use under the [PolyForm Noncommercial License 1.0.0](LICENSE.md). You can read, run and change it, and share your changes under the same terms. Selling it, or using it in something you sell, isn't allowed.
