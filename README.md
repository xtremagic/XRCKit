# XRCKit

XRCKit is a Swift package for using an **XRC** Bluetooth LE remote in an iOS app: let the user choose
their remote, stay connected to it, receive its button presses, and make it vibrate.

> **Status: early development (unreleased).** The API may change before 1.0. XRCKit works with remotes
> running firmware 2.1.x (2.1.2 is the reference) and with the 2.2 protocol, which no firmware implements
> yet; see `device` for what the connected remote offers.

## Features

- Explicit selection: XRCKit never connects to a remote the user didn't choose, and never switches to
  another remote while the chosen one is away.
- Two ways to choose a remote: the system accessory picker (AccessorySetupKit), or your own list of
  nearby remotes (Core Bluetooth). Chosen automatically from your app's Info.plist.
- Remembers the selection and reconnects to it, and only to it.
- Button pressed and released events, as `AsyncStream`s, with any number of independent subscribers.
- Simple vibration (three strengths, 20 ms to 2 s) and identification.
- Firmware version, when the remote reports it, and detection of firmware that needs an update.
- `@Observable` state for SwiftUI and UIKit, `async`/`await`, typed errors, Swift 6 strict concurrency.
- No dependencies. No Bluetooth activity, and no permission prompt, until you start using a remote.

## Requirements

- iOS 18.0 or later; Swift 6.2 or later (Xcode 26 or later).
- An XRC remote. Bluetooth doesn't work in the iOS Simulator: the package builds and its tests run
  there, but connecting to a remote needs a device.

## Installation

Add the package to your app with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/xtremagic/XRCKit.git", .upToNextMinor(from: "0.1.0")),
],
targets: [
    .target(name: "MyApp", dependencies: ["XRCKit"]),
]
```

No version has been tagged yet; until then, depend on a specific revision.

## Quick start

```swift
import SwiftUI
import XRCKit

@main
struct MyApp: App {
    @State private var remote = XRCRemote()

    var body: some Scene {
        WindowGroup {
            ContentView(remote: remote)
                .task { remote.start() }   // reconnects to the remembered remote, if any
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

## Documentation

- [Getting Started](Sources/XRCKit/XRCKit.docc/GettingStarted.md): setup, Info.plist, selection.
- [Choosing a remote](Sources/XRCKit/XRCKit.docc/ChoosingARemote.md): the two selection modes.
- [Events and timing](Sources/XRCKit/XRCKit.docc/EventsAndTiming.md): what event streams guarantee.
- The API reference is a DocC catalog: in Xcode, choose **Product > Build Documentation**.

## Building and testing

```sh
swift build
swift test        # runs on the Mac, with a simulated Bluetooth environment
```

On an iOS Simulator:

```sh
xcodebuild test -scheme XRCKit \
  -destination 'platform=iOS Simulator,name=iPhone 17e' \
  -parallel-testing-enabled NO
```

A separate client package, `Tests/Fixtures/ClientPackage`, checks the public API from another module:

```sh
swift test --package-path Tests/Fixtures/ClientPackage
```

The tests use a simulated Bluetooth environment (several remotes, range, Bluetooth state, permission);
they don't need, and never use, a real remote.

## License

The license hasn't been chosen yet. Until a `LICENSE` file is added, no license is granted.
