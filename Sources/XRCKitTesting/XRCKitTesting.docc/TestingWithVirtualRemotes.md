# Testing with virtual remotes

Act on a virtual remote as a hand would, and check what your app and the remote did.

## Overview

The examples below are compiled and run by XRCKit's own tests, from a separate package. Each starts from
a new ``XRCSimulator``: simulators share nothing, so tests that use them can run in parallel.

### 1. Create a virtual remote

```swift
let simulator = XRCSimulator()
let virtualRemote = simulator.addRemote(name: "XRC", firmware: .v2_1_2)
```

The remote is turned on and within reach. ``XRCVirtualFirmware/v2_1_2`` is the default; see
``XRCVirtualFirmware`` for the other profiles.

### 2. Connect without hardware

```swift
let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
// remote.connectionState == .connected
```

``XRCSimulator/makeRemote(connectedTo:configuration:)`` selects the virtual remote in Core Bluetooth mode
and waits for the connection: discovery, connection and the firmware's description are XRCKit's real
steps. To test your own selection code, create the remote with ``XRCSimulator/makeRemote(configuration:)``
and let your code call `XRCRemote.select()`: in AccessorySetupKit mode the simulator answers for
the system picker (``XRCSimulator/pickerResponse``).

### 3. Press the button

```swift
let events = remote.events()      // subscribe before acting
virtualRemote.pressButton()
await simulator.advance(by: .seconds(1))
virtualRemote.releaseButton()
await simulator.settle()

var kinds: [XRCEvent.Kind] = []
for await event in events {
    kinds.append(event.kind)
    if kinds.count == 2 { break }
}
// kinds == [.buttonPressed, .buttonReleased], one second apart
```

``XRCVirtualRemote/click()`` presses and releases at once.

### 4. Double tap

```swift
let events = remote.events()      // exclusive tap mode, the default
virtualRemote.doubleTap()         // a tap, then a double tap, as firmware 2.1.2 reports them
await simulator.advance(by: .milliseconds(500))   // past XRCKit's tap window

var iterator = events.makeAsyncIterator()
let kind = await iterator.next()?.kind   // .doubleTap: the first tap was absorbed
```

The virtual remote reports a double tap as the real one does: a tap first. In exclusive mode XRCKit holds
a tap for its tap window and drops it when a double tap follows; in immediate mode you receive both. Use
``XRCVirtualRemote/taps(_:)`` for rapid taps.

### 5. Magnet

```swift
virtualRemote.setMagnet(true)
await simulator.settle()
// remote.isMagnetDetected == true
```

### 6. Orientation

```swift
let changes = remote.motion.orientationChanges()   // asks the remote for its accelerometer
virtualRemote.startMotion(.flat(for: .seconds(1)).then(.tilt(towards: .left, degrees: 90, over: .seconds(1))))
await simulator.advance(by: .seconds(3))

var last: XRCOrientation?
for await orientation in changes {
    last = orientation
    if orientation.position == .rightSideUp { break }
}
virtualRemote.stopMotion()
// last?.position == .rightSideUp: rolled to its left, its right side is up
```

``XRCMotionScenario`` describes readings over time: positions, tilts, changes, rotations, shakes, and
seeded noise that is the same on every run. The virtual remote sends them about twenty times a second,
only while an app asks for them.

### 7. Check a vibration

```swift
try await remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
let length = virtualRemote.currentPlayback?.length   // .known(420 ms): firmware 2.1.2 adds 20 ms
await simulator.advance(by: .milliseconds(420))
// remote.isVibrating == false: the end was reported
```

``XRCVirtualRemote/playbacks`` keeps what the remote played: the steps or effects it decoded from the
bytes it received, their length (known, estimated or endless) and how each ended.

### 8. Check the screen

```swift
try await remote.screen.show(XRCScreenText("A♠"))
let text = virtualRemote.screen.content.readableText      // "A♠", drawn by the remote's font

let image = XRCScreenImage { x, y in (x / 8 + y / 8).isMultiple(of: 2) }
// XRCKit spaces screen updates 200 ms apart: with manual timing, run() moves time while it waits.
try await simulator.run { try await remote.screen.show(image) }
let pixels = virtualRemote.screen.content.pixels          // the exact pixels received
```

A text is known as text: the remote draws it with its own font, so its pixels are unknown. An image is
known pixel for pixel, rebuilt from the bytes the remote received.

### 9. Disconnect and reconnect

```swift
virtualRemote.leaveRange()                 // the connection is lost
await simulator.settle()
// remote.connectionState == .waitingForRemote
virtualRemote.returnToRange()              // XRCKit reconnects on its own
await simulator.settle()
// .connected

remote.disconnect()                        // a voluntary disconnection, remembered
await simulator.settle()
// .idle, until start()
remote.start()
await simulator.settle()
// .connected
```

``XRCVirtualRemote/powerOff()``, ``XRCVirtualRemote/powerOn()`` and ``XRCVirtualRemote/restart()`` act
on the remote itself: a restart clears its screen and its input states, as a real boot does. Creating a
new `XRCRemote` from the same simulator is like relaunching the app: the remote keeps its state, and the
new `XRCRemote` connects to the remembered remote by itself, unless the earlier one called `disconnect()`
or `XRCConfiguration/connectsAutomatically` is false. Releasing an `XRCRemote` doesn't end its simulated
connection: call `pause()` on it first to stand for the end of the earlier launch.

### 10. Simulate an error

```swift
virtualRemote.faults.refusesCommands = .busy
do {
    try await remote.vibrate()
} catch {
    // error == .busy; virtualRemote.refusals records it
}
```

``XRCVirtualRemote/Faults`` covers refused connections, refused or unanswered commands, delayed or lost
notifications, delayed write responses and a link held by another app. Set
``XRCSimulator/availability`` to simulate Bluetooth turned off or not allowed.

### 11. Use the virtual clock

```swift
let simulator = XRCSimulator()               // manual timing: time moves only when asked
let start = simulator.now

// identify() waits about two seconds on the remote: run() moves time while it waits.
try await simulator.run { try await remote.identify() }
await simulator.advance(by: .seconds(10))    // no real waiting
// simulator.now - start: ten seconds and a bit, in a few milliseconds
```

XRCKit's timers (tap window, timeouts, reconnection delays, screen spacing) all run on the simulator's
clock, ``XRCSimulator/virtualClock``. Tests don't depend on the machine's speed.

### 12. Several remotes

```swift
let left = simulator.addRemote(name: "Left")
let right = simulator.addRemote(name: "Right", firmware: .experimental2_2())

var first = XRCConfiguration()
first.selectionKey = "left"
var second = XRCConfiguration()
second.selectionKey = "right"
let leftRemote = try await simulator.makeRemote(connectedTo: left, configuration: first)
let rightRemote = try await simulator.makeRemote(connectedTo: right, configuration: second)

right.powerOff()                             // only the right one is affected
```

Each virtual remote has its own identity, name, firmware and state.

### 13. Swift Testing

```swift
@MainActor
@Suite struct CardRevealTests {
    @Test func aBusyRemoteReportsTheError() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
        reveal.start()
        await simulator.settle()

        virtualRemote.faults.refusesCommands = .busy
        virtualRemote.doubleTap()
        await simulator.advance(by: .milliseconds(500))

        #expect(reveal.lastError == .busy)
    }
}
```

### 14. XCTest

```swift
@MainActor
final class CardRevealXCTests: XCTestCase {
    func testOutOfRangeRemoteReconnects() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        virtualRemote.leaveRange()
        await simulator.settle()
        XCTAssertEqual(remote.connectionState, .waitingForRemote)
        virtualRemote.returnToRange()
        await simulator.settle()
        XCTAssertEqual(remote.connectionState, .connected)
    }
}
```

### 15. SwiftUI previews

```swift
@MainActor
func previewRemote() -> XRCRemote {
    let simulator = XRCSimulator(timing: .realTime)
    let virtualRemote = simulator.addRemote(name: "Preview")
    let remote = simulator.makeRemote()
    Task { try? await simulator.connect(remote, to: virtualRemote) }
    return remote
}

#Preview {
    RemoteStatusView(remote: previewRemote())
}
```

Use ``XRCSimulator/Timing/realTime`` in previews and demos: time passes by itself. The `XRCRemote`
keeps its simulator alive. Keep a reference to the ``XRCVirtualRemote`` to drive it from a control panel,
as the XRCDemo app's Virtual Remote mode does.
