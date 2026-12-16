# Quick start

Connect an app to a virtual remote and check what it does, in a test.

## Add the product

Add XRCKitTesting to your test target, or to the app target if you want a virtual remote in a demo or a
preview. Your app code keeps using XRCKit alone.

```swift
.testTarget(
    name: "MyAppTests",
    dependencies: [
        "MyApp",
        .product(name: "XRCKit", package: "XRCKit"),
        .product(name: "XRCKitTesting", package: "XRCKit"),
    ]
)
```

## Write a test

Create a simulator and a virtual remote, then an `XRCRemote` connected to it. Give that remote
to the code you test, act on the virtual remote as a hand would, and check the result on either side.

```swift
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Test func doubleTapRevealsTheCard() async throws {
    let simulator = XRCSimulator()
    let virtualRemote = simulator.addRemote()
    let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
    let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
    reveal.start()
    await simulator.settle()

    virtualRemote.doubleTap()
    await simulator.advance(by: .milliseconds(500))

    #expect(virtualRemote.screen.content.readableText == "Q♥")
    #expect(virtualRemote.playbacks.count == 1)
}
```

`CardReveal` is the app's own code: it listens to `XRCRemote.events(maximumAge:taps:)`, shows a
card with `XRCScreen.show(_:)` and vibrates. Nothing in it knows about the
simulator.

## Control time

A simulator starts with manual timing: time stands still until you move it.

- ``XRCSimulator/settle()`` lets the work already started finish, without moving time.
- ``XRCSimulator/advance(by:)`` moves time, deadline by deadline: a tap window, a timeout, the end of a
  vibration. A second of simulated time takes no real time.
- ``XRCSimulator/run(timeLimit:_:)`` runs a call that waits on time, such as `XRCRemote.identify()` or two
  screen updates in a row, and moves time while it waits.

A call that never returns in a test usually waits for time: wrap it in ``XRCSimulator/run(timeLimit:_:)``.
If it waits for something time doesn't bring, such as an event nobody sends, `run` gives up after its
time limit (60 seconds of virtual time by default) and throws `XRCError.timedOut`.

## Next steps

- <doc:TestingWithVirtualRemotes> shows every action and check, in fifteen examples.
- <doc:SimulationFidelity> lists what a virtual remote reproduces, and what it doesn't.
