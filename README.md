# XRCKit

XRCKit is a Swift package for using an **XRC** Bluetooth LE remote in an iOS app: let the user choose
their remote, stay connected to it, receive its button presses, make it vibrate, show texts and images on
its screen and follow its motion, including its turns.

Current version: 0.5.0. The API may evolve before version 1.0.

## Features

- Explicit selection: XRCKit never connects to a remote the user didn't choose, and never switches to
  another remote while the chosen one is away.
- Two ways to choose a remote: the system accessory picker (AccessorySetupKit), or your own list of
  nearby remotes (Core Bluetooth). Chosen automatically from your app's Info.plist.
- Remembers the selection and connects to it automatically, and only to it; `disconnect()`, `pause()` and
  `forget()` for apps that share the remote or let it sleep.
- Button, magnet, tap and double-tap events, as `AsyncStream`s, with any number of independent
  subscribers; one event per gesture (a double tap never preceded by a tap), or taps as reported; states
  known without being mistaken for events; no replay after a reconnection.
- Haptics: simple vibrations (three strengths, 20 ms to 2 s), 15 predefined patterns, custom patterns of
  vibration steps or of the haptic chip's effects, playback state and capabilities; one playback at a time,
  nothing queued, every pattern checked before sending and never altered; identification of the remote in
  use.
- Short texts and card suits on the remote's screen, checked before sending, with honest status: the
  remote never reports what its screen shows; an explicit conversion for text typed by users.
- Images on the screen, from a `CGImage`, a `UIImage`, an `NSImage`, image data or your own pixels:
  fit, fill or pixel-for-pixel placement, rotation, transparency, threshold, dithering and inversion;
  a preview of exactly the pixels sent; an observable transfer, completed or stopped cleanly, never
  replayed after a reconnection.
- Accelerometer and gyroscope readings in physical units and in the remote's axes, and the remote's tilt
  (face up, face down, on a side…) with hysteresis; sensors subscribed only while a stream needs them.
- **Experimental:** quarter and half turns of the remote, recognized from its gyroscope with calibrated
  presets (Standard, Strict, Sensitive), and the angle turned relative to a reference, with the gyroscope's
  offset removed at rest.
- Works with firmware 2.1.x and the 2.2 protocol: firmware version, capabilities, and honest limits for
  older firmware (no made-up time, sequence number or state).
- Several remotes at once, one `XRCRemote` each.
- `@Observable` state for SwiftUI and UIKit, `async`/`await`, typed errors, Swift 6 strict concurrency.
- No dependencies. No Bluetooth activity, and no permission prompt, until you start using a remote.
- **XRCKitTesting**, a separate product: virtual remotes that run XRCKit's real engine, to develop, test,
  preview and demo an app without a remote, Bluetooth or permission, with a virtual clock for
  deterministic tests.
- **XRCKitUI**, an optional product (iOS 18 or later): a ready-made SwiftUI interface for a remote, in
  five tabs (Remote, Live Events, Haptics, Screen, Motion) with an event log, the interface of the example
  app. Motion includes a 3D figure of the remote and **Rotation Lab** (experimental), to measure rotation angles and
  explore turn detection without writing code; Screen, the 52 playing cards and a **Drawing** canvas with
  Auto Send; Haptics, **Loop** with an interval. Your app can add its own toolbar item, Remote sections and
  log entries.

## Requirements and compatibility

- iOS 18.0 or later; Swift 6.2 or later (Xcode 26 or later).
- An XRC remote. Bluetooth doesn't work in the iOS Simulator: the package builds and its tests run
  there, but connecting to a remote needs a device. Without one, use XRCKitTesting's virtual remotes.
- Firmware: XRCKit works with remotes running firmware 2.1.x (2.1.2 is the reference) and with the 2.2
  protocol, which no firmware implements yet; see `device` for what the connected remote offers. Only part
  of XRCKit has been checked on a real remote so far (see
  [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md)); the rest is tested in
  simulation only.

## Installation

Add the package to your app with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/xtremagic/XRCKit.git", .upToNextMinor(from: "0.5.0")),
],
targets: [
    .target(name: "MyApp", dependencies: [
        "XRCKit",
        .product(name: "XRCKitUI", package: "XRCKit"),        // optional: the ready-made interface
    ]),
    .testTarget(name: "MyAppTests", dependencies: [
        "MyApp",
        .product(name: "XRCKitTesting", package: "XRCKit"),   // virtual remotes, for tests only
    ]),
]
```

Only `XRCKit` is required. XRCKitUI is optional: add it only if you want the ready-made interface
(`import XRCKitUI`, then show `XRCDashboard`; see [the dashboard](Sources/XRCKitUI/XRCKitUI.docc/XRCKitUI.md)).
It needs iOS 18 or later and is empty on other platforms. XRCKitTesting and XRCKitUI depend on XRCKit only,
never the reverse: an app that links only XRCKit contains no simulation code and no interface. XRCKitUI
doesn't depend on XRCKitTesting.

Before 1.0, a minor version may break the API: `.upToNextMinor` keeps your app on 0.5.x.

## Versions

Three version numbers are independent:

- **XRCKit**, this package: Semantic Versioning, tags `vX.Y.Z`; this release is 0.5.0. Changes are listed
  in [CHANGELOG.md](CHANGELOG.md). Earlier versions (0.2.0 to 0.4.0) are no longer published:
  depend on 0.5.0 or later.
- **The remote's firmware**: 2.1.x today, and the 2.2 protocol. XRCKit reads it at each connection
  (`device.firmwareVersion`, `device.support`); see
  [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md).
- **XRCDemo**, the example app: not released on its own; it builds against the XRCKit of the same
  checkout, and the version in its Xcode project is the app's, not XRCKit's.

## Quick start

```swift
import SwiftUI
import XRCKit

@main
struct MyApp: App {
    @State private var remote = XRCRemote()

    var body: some Scene {
        WindowGroup {
            ContentView(remote: remote)   // reconnects to the remembered remote, if any
        }
    }
}

struct ContentView: View {
    let remote: XRCRemote
    @State private var presses = 0

    var body: some View {
        VStack(spacing: 16) {
            Text(remote.selection?.name ?? "No remote")
            Text(remote.connectionState.description)
            Text("Presses: \(presses)")
            Button("Vibrate") { Task { try? await remote.vibrate() } }
        }
        .task {
            for await event in remote.events() where event.kind == .buttonPressed {
                presses += 1
            }
        }
    }
}
```

Choosing a remote depends on the selection mode; see
[Getting Started](Sources/XRCKit/XRCKit.docc/GettingStarted.md).

### Testing without a remote

```swift
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Test func doubleTapRevealsTheCard() async throws {
    let simulator = XRCSimulator()                 // virtual Bluetooth, virtual clock
    let virtualRemote = simulator.addRemote()      // firmware 2.1.2's behavior
    let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
    let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))   // your app's code
    reveal.start()
    await simulator.settle()

    virtualRemote.doubleTap()
    await simulator.advance(by: .milliseconds(500))   // no real waiting

    #expect(virtualRemote.screen.content.readableText == "Q♥")
    #expect(virtualRemote.playbacks.count == 1)
}
```

A virtual remote is not a real one: test on hardware before you release. See
[What a virtual remote reproduces](Sources/XRCKitTesting/XRCKitTesting.docc/SimulationFidelity.md).

### Haptics

```swift
try await remote.vibrate(.short)                       // a simple vibration
try await remote.haptics.play(.doublePulse)            // a predefined pattern

let code = try XRCHapticPattern([                      // a custom pattern: long, short, short
    .vibrate(.strong, for: .milliseconds(400)),
    .vibrate(.light, for: .milliseconds(100)),
    .vibrate(.strong, for: .milliseconds(100)),
])
try await remote.haptics.play(code)
try await remote.haptics.waitUntilFinished()           // until the remote reports the end
```

See [Using haptics](Sources/XRCKit/XRCKit.docc/UsingHaptics.md) for the limits of each firmware.

### Screen

```swift
try await remote.screen.show(XRCScreenText("A♠"))        // a text

let logo = try XRCScreenImage(UIImage(named: "Logo")!)   // a picture, fitted and centered
try await remote.screen.show(logo)                       // returns once every byte is acknowledged

let photo = try await XRCScreenImage.converting(imageData: data, conversion: .photo)
try await remote.screen.show(photo)
try await remote.screen.clear()
```

See [Using screen images](Sources/XRCKit/XRCKit.docc/UsingScreenImages.md) for placement, conversion,
previews and transfers.

### Motion

```swift
for await orientation in remote.motion.orientationChanges() {   // tilt, from the accelerometer
    if orientation.position == .faceDown { reveal() }
}

for await turn in remote.motion.turns() {                       // experimental: turns, from the gyroscope
    if turn.size == .quarter, turn.direction == .clockwise { nextCard() }
}
```

Turn recognition is experimental: its thresholds come from one calibration on one remote. See
[Detecting turns](Sources/XRCKit/XRCKit.docc/DetectingTurns.md).

### Ready-made interface

With the optional XRCKitUI product, one view shows the whole dashboard:

```swift
import SwiftUI
import XRCKit
import XRCKitUI

@main
struct MyApp: App {
    @State private var model = XRCDashboardModel(remote: XRCRemote())

    var body: some Scene {
        WindowGroup {
            XRCDashboard(model: model)   // Remote, Live Events, Haptics, Screen, Motion, and the log
        }
    }
}
```

See [the dashboard](Sources/XRCKitUI/XRCKitUI.docc/XRCKitUI.md) to add your app's own features to it.

## Documentation

- [Getting Started](Sources/XRCKit/XRCKit.docc/GettingStarted.md): setup, Info.plist, selection.
- [Choosing a remote](Sources/XRCKit/XRCKit.docc/ChoosingARemote.md): the two selection modes.
- [Staying connected](Sources/XRCKit/XRCKit.docc/StayingConnected.md): automatic connection, disconnect,
  pause and forget, sharing the remote, background use.
- [Events and timing](Sources/XRCKit/XRCKit.docc/EventsAndTiming.md): what event streams guarantee.
- [Using haptics](Sources/XRCKit/XRCKit.docc/UsingHaptics.md): vibrations, patterns, effects, playback,
  interruptions.
- [Using the screen](Sources/XRCKit/XRCKit.docc/UsingTheScreen.md): texts, card suits, fast updates.
- [Using screen images](Sources/XRCKit/XRCKit.docc/UsingScreenImages.md): converting pictures, previews,
  transfers.
- [Using motion](Sources/XRCKit/XRCKit.docc/UsingMotion.md): axes, units, rate, orientation, energy.
- [Detecting turns](Sources/XRCKit/XRCKit.docc/DetectingTurns.md): turn recognition and relative rotation
  (experimental), their presets and limits.
- [Firmware compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md): supported firmware and
  their guarantees.
- XRCKitTesting: [Quick start](Sources/XRCKitTesting/XRCKitTesting.docc/QuickStart.md),
  [Testing with virtual remotes](Sources/XRCKitTesting/XRCKitTesting.docc/TestingWithVirtualRemotes.md)
  (fifteen examples), [What a virtual remote reproduces](Sources/XRCKitTesting/XRCKitTesting.docc/SimulationFidelity.md).
- XRCKitUI: [The dashboard](Sources/XRCKitUI/XRCKitUI.docc/XRCKitUI.md): showing it, the tab in use,
  adding the app's own features, connection settings, the Motion figure, Rotation Lab, drawing, Loop.
- The API reference is three DocC catalogs, XRCKit, XRCKitTesting and XRCKitUI: in Xcode, choose
  **Product > Build Documentation**.

## Example app

[`Examples/XRCDemo`](Examples/XRCDemo/README.md) is an iOS app built on XRCKit's public API: choosing and
connecting a remote, live events, the event log, haptics (vibrations, effects, the pattern editor, Loop and
Interval) and `identify()`, screen texts and images (including the 52 playing cards), a PencilKit drawing
with Auto Send, motion with a 3D orientation figure, and turns and Rotation Lab (both experimental). Its
interface is XRCKitUI's `XRCDashboard`; the app adds its **Virtual Remote** mode, which runs on the iOS Simulator, without hardware or Bluetooth: a
panel plays the remote's button, magnet, taps, orientation and range, and shows its screen and vibrations.
Open `Examples/XRCDemo/XRCDemo.xcodeproj`; it uses the package from this repository.

## Building and testing

```sh
swift build
swift test        # runs on the Mac, with a simulated Bluetooth environment
```

On an iOS Simulator (also runs XRCKitUI's tests, which exist only on iOS):

```sh
xcodebuild test -scheme XRCKit-Package \
  -destination 'platform=iOS Simulator,name=iPhone 17e' \
  -parallel-testing-enabled NO
```

A separate client package, `Tests/Fixtures/ClientPackage`, checks the public API from another module, and
compiles and runs XRCKitTesting's documentation examples (Swift Testing and XCTest):

```sh
swift test --package-path Tests/Fixtures/ClientPackage
```

The tests use XRCKitTesting's simulated Bluetooth environment (several remotes, range, Bluetooth state,
permission); they don't need, and never use, a real remote. The virtual firmware is checked against the
protocol's constants and encodings independently of XRCKit's own encoders.

## License

XRCKit is available under the [Apache License 2.0](LICENSE). Copyright 2026 Xtremagic; see [NOTICE](NOTICE).

The license covers the code, not the names: it grants no right to use the names XRC and Xtremagic, or their
logos, beyond describing the origin of the software (section 6 of the license).
