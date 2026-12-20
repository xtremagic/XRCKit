import SwiftUI
import XRCKit
import XRCKitTesting

// The code samples of the XRCKitTesting documentation, compiled from a separate package to keep them
// correct. Each function is one example; the tests of this package run them.

@MainActor
public enum TestingSnippets {
    // 1. Create a virtual remote.
    public static func createVirtualRemote() -> (XRCSimulator, XRCVirtualRemote) {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote(name: "XRC", firmware: .v2_1_2)
        return (simulator, virtualRemote)
    }

    // 2. Connect an app without hardware.
    public static func connectWithoutHardware() async throws -> XRCConnectionState {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        return remote.connectionState   // .connected, without Bluetooth or permission
    }

    // 3. Press the button.
    public static func pressTheButton() async throws -> [XRCEvent.Kind] {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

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
        return kinds                      // [.buttonPressed, .buttonReleased]
    }

    // 4. Double tap.
    public static func doubleTap() async throws -> XRCEvent.Kind? {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        let events = remote.events()      // exclusive tap mode, the default
        virtualRemote.doubleTap()         // a tap, then a double tap, as firmware 2.1.2 reports them
        await simulator.advance(by: .milliseconds(500))   // past XRCKit's tap window

        var iterator = events.makeAsyncIterator()
        return await iterator.next()?.kind   // .doubleTap: the first tap was absorbed
    }

    // 5. Magnet.
    public static func magnet() async throws -> Bool? {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        virtualRemote.setMagnet(true)
        await simulator.settle()
        return remote.isMagnetDetected    // true
    }

    // 6. Orientation.
    public static func orientation() async throws -> XRCOrientation.Position? {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        let changes = remote.motion.orientationChanges()   // asks the remote for its accelerometer
        virtualRemote.startMotion(.flat(for: .seconds(1)).then(.tilt(towards: .left, degrees: 90, over: .seconds(1))))
        await simulator.advance(by: .seconds(3))

        var last: XRCOrientation?
        for await orientation in changes {
            last = orientation
            if orientation.position == .rightSideUp { break }
        }
        virtualRemote.stopMotion()
        return last?.position             // .rightSideUp: rolled to its left, its right side is up
    }

    // 7. Check a vibration.
    public static func checkVibration() async throws -> (XRCVirtualHapticPlayback.Length?, Bool) {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        try await remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
        let length = virtualRemote.currentPlayback?.length   // .known(420 ms): firmware 2.1.2 adds 20 ms
        await simulator.advance(by: .milliseconds(420))
        return (length, remote.isVibrating)                  // the end is reported: false
    }

    // 8. Check the screen.
    public static func checkScreen() async throws -> (String?, XRCScreenImage?) {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        try await remote.screen.show(XRCScreenText("A♠"))
        let text = virtualRemote.screen.content.readableText      // "A♠", drawn by the remote's font

        let image = XRCScreenImage { x, y in (x / 8 + y / 8).isMultiple(of: 2) }
        // XRCKit spaces screen updates 200 ms apart: with manual timing, run() moves time while it waits.
        try await simulator.run { try await remote.screen.show(image) }
        return (text, virtualRemote.screen.content.pixels)        // the exact pixels received
    }

    // 9. Disconnect and reconnect.
    public static func disconnectAndReconnect() async throws -> [XRCConnectionState] {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        var states: [XRCConnectionState] = []

        virtualRemote.leaveRange()                 // the connection is lost
        await simulator.settle()
        states.append(remote.connectionState)      // .waitingForRemote
        virtualRemote.returnToRange()              // XRCKit reconnects on its own
        await simulator.settle()
        states.append(remote.connectionState)      // .connected

        remote.disconnect()                        // a voluntary disconnection
        await simulator.settle()
        states.append(remote.connectionState)      // .idle, until start()
        remote.start()
        await simulator.settle()
        states.append(remote.connectionState)      // .connected
        return states
    }

    // 10. Simulate an error.
    public static func simulateAnError() async throws -> XRCError? {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        virtualRemote.faults.refusesCommands = .busy
        do {
            try await remote.vibrate()
            return nil
        } catch {
            return error                            // .busy; virtualRemote.refusals records it
        }
    }

    // 11. Use the virtual clock.
    public static func virtualClock() async throws -> Duration {
        let simulator = XRCSimulator()               // manual timing: time moves only when asked
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let start = simulator.now

        // identify() waits about two seconds on the remote: run() moves time while it waits.
        try await simulator.run { try await remote.identify() }
        await simulator.advance(by: .seconds(10))    // no real waiting
        return simulator.now - start                 // 10 s and a bit, in a few milliseconds
    }

    // 12. Several remotes.
    public static func severalRemotes() async throws -> (String?, String?) {
        let simulator = XRCSimulator()
        let left = simulator.addRemote(name: "Left")
        let right = simulator.addRemote(name: "Right", firmware: .experimental2_2())

        var first = XRCConfiguration()
        first.selectionKey = "left"
        var second = XRCConfiguration()
        second.selectionKey = "right"
        let leftRemote = try await simulator.makeRemote(connectedTo: left, configuration: first)
        let rightRemote = try await simulator.makeRemote(connectedTo: right, configuration: second)

        right.powerOff()                             // only the right one is affected
        await simulator.settle()
        return (leftRemote.device?.firmwareVersion, rightRemote.device?.firmwareVersion)
    }
}

// 15. A SwiftUI preview with a virtual remote.
struct RemoteStatusView: View {
    let remote: XRCRemote

    var body: some View {
        VStack(spacing: 8) {
            Text(remote.selection?.name ?? "No remote")
            Text(remote.connectionState.description)
            if remote.isButtonPressed == true {
                Text("Button pressed")
            }
        }
    }
}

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
