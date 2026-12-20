<p align="center">
  <img src="Documentation/Assets/xrckit-icon.png" width="128" height="128" alt="XRCKit icon">
</p>

<h1 align="center">XRCKit</h1>

<p align="center">A Swift SDK for connecting to the XRC remote over Bluetooth:<br>events, haptics, screen and motion, from SwiftUI or UIKit.</p>

<p align="center">
  <a href="Documentation/Screenshots/remote.webp"><img src="Documentation/Screenshots/remote.webp" width="18.5%" alt="Remote tab: the connected XRC remote and its connection controls"></a>
  <a href="Documentation/Screenshots/live-events.webp"><img src="Documentation/Screenshots/live-events.webp" width="18.5%" alt="Live Events tab: button, magnet, tap and double-tap events"></a>
  <a href="Documentation/Screenshots/screen-playing-card.webp"><img src="Documentation/Screenshots/screen-playing-card.webp" width="18.5%" alt="Screen tab: a playing card shown on the remote's screen"></a>
  <a href="Documentation/Screenshots/motion-charts.webp"><img src="Documentation/Screenshots/motion-charts.webp" width="18.5%" alt="Motion tab: accelerometer and gyroscope charts"></a>
  <a href="Documentation/Screenshots/rotation-lab.webp"><img src="Documentation/Screenshots/rotation-lab.webp" width="18.5%" alt="Rotation Lab: the angle turned since a reference, on a dial"></a>
</p>

<p align="center"><sub>XRCDemo, the example app, on iPhone.</sub></p>

Current version: 0.5.0. The API may evolve before version 1.0.

## Features

- **Bluetooth connectivity.** The user chooses a remote with the system accessory picker or your own list. XRCKit remembers it and reconnects to it, and only to it.
- **Button, magnet and tap events.** Async streams of presses, releases, magnet changes, taps and double taps.
- **Haptic feedback and custom patterns.** Vibrations, predefined patterns, the haptic chip's effect library and your own patterns, checked before they are sent.
- **Text, images and drawing.** Short texts with card suits, and any picture converted to the 128 × 64 screen, with an exact preview.
- **Accelerometer and gyroscope.** Readings in physical units, with sensors on only while you listen.
- **Orientation and rotation detection.** Face up, face down and on its sides; quarter and half turns (experimental).
- **SwiftUI components.** A ready-made dashboard for a remote, which your app can extend.
- **Virtual Remote and testing utilities.** Virtual remotes that run XRCKit's real engine, with a virtual clock, for tests and previews without hardware.

Built for Swift 6 strict concurrency, with `@Observable` state, `async`/`await` and typed errors. No third-party dependencies.

## Requirements

- iOS 18 or later.
- Swift 6.2 or later (Xcode 26 or later).
- An XRC remote with firmware 2.1.x. See [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md).

The iOS Simulator has no Bluetooth: use a virtual remote there.

## Installation

Add XRCKit with Swift Package Manager. In Xcode, choose **File > Add Package Dependencies** and enter:

```
https://github.com/xtremagic/XRCKit.git
```

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/xtremagic/XRCKit.git", .upToNextMinor(from: "0.5.0")),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "XRCKit", package: "XRCKit"),
        .product(name: "XRCKitUI", package: "XRCKit"),        // optional
    ]),
    .testTarget(name: "MyAppTests", dependencies: [
        "MyApp",
        .product(name: "XRCKitTesting", package: "XRCKit"),
    ]),
]
```

Before 1.0, a minor version may change the API: `.upToNextMinor` keeps your app on 0.5.x.

## Quick Start

```swift
import SwiftUI
import XRCKit

@main
struct MyApp: App {
    @State private var remote = XRCRemote()

    var body: some Scene {
        WindowGroup { ContentView(remote: remote) }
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
            Button("Show the Ace of Spades") {
                Task { try? await remote.screen.show(XRCScreenText("A♠")) }
            }
        }
        .task {
            for await event in remote.events() where event.kind == .buttonPressed {
                presses += 1
            }
        }
    }
}
```

To let the user choose a remote, see [Getting Started](Sources/XRCKit/XRCKit.docc/GettingStarted.md).

## Package Products

| Product | Purpose |
| --- | --- |
| `XRCKit` | Connection, events, haptics, screen and motion. |
| `XRCKitUI` | `XRCDashboard`, a ready-made SwiftUI interface in five tabs. Optional. |
| `XRCKitTesting` | Virtual remotes and a virtual clock for tests and previews. |

XRCKitUI and XRCKitTesting depend on XRCKit only. An app that links only XRCKit contains no interface and no simulation code.

```swift
import SwiftUI
import XRCKit
import XRCKitUI

struct DashboardView: View {
    @State private var model = XRCDashboardModel(remote: XRCRemote())

    var body: some View {
        XRCDashboard(model: model)   // Remote, Live Events, Haptics, Screen and Motion
    }
}
```

## Example App

**[XRCDemo](Examples/XRCDemo/README.md)** shows every feature of XRCKit, with a physical remote or a virtual one. Open `Examples/XRCDemo/XRCDemo.xcodeproj` and run.

## Documentation

- [Getting Started](Sources/XRCKit/XRCKit.docc/GettingStarted.md)
- [Choosing a Remote](Sources/XRCKit/XRCKit.docc/ChoosingARemote.md)
- [Staying Connected](Sources/XRCKit/XRCKit.docc/StayingConnected.md)
- [Events and Timing](Sources/XRCKit/XRCKit.docc/EventsAndTiming.md)
- [Using Haptics](Sources/XRCKit/XRCKit.docc/UsingHaptics.md)
- [Using the Screen](Sources/XRCKit/XRCKit.docc/UsingTheScreen.md) and [Using Screen Images](Sources/XRCKit/XRCKit.docc/UsingScreenImages.md)
- [Using Motion](Sources/XRCKit/XRCKit.docc/UsingMotion.md) and [Detecting Turns](Sources/XRCKit/XRCKit.docc/DetectingTurns.md) (experimental)
- [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md)
- XRCKitTesting: [Quick Start](Sources/XRCKitTesting/XRCKitTesting.docc/QuickStart.md), [Testing with Virtual Remotes](Sources/XRCKitTesting/XRCKitTesting.docc/TestingWithVirtualRemotes.md), [What a Virtual Remote Reproduces](Sources/XRCKitTesting/XRCKitTesting.docc/SimulationFidelity.md)
- XRCKitUI: [The Dashboard](Sources/XRCKitUI/XRCKitUI.docc/XRCKitUI.md)

The full API reference is in three DocC catalogs. In Xcode, choose **Product > Build Documentation**.

Release notes are in [CHANGELOG.md](CHANGELOG.md).

## License

XRCKit is available under the [Apache License 2.0](LICENSE). Copyright 2026 Xtremagic. See [NOTICE](NOTICE).

The license doesn't grant the right to use the XRC and Xtremagic names or logos, beyond describing the origin of the software.
