# Getting Started

Set up your app, let the user choose a remote, and react to its button.

## Declare Bluetooth use

XRCKit picks a selection mode from your app's Info.plist (see <doc:ChoosingARemote>).

**To use the system accessory picker** (AccessorySetupKit, recommended when your app uses no other
Bluetooth device), add:

```xml
<key>NSAccessorySetupKitSupports</key>
<array>
    <string>Bluetooth</string>
</array>
<key>NSAccessorySetupBluetoothServices</key>
<array>
    <string>C03F7B7D-8435-4E73-9C74-324EA16AC520</string>
</array>
```

Once an app declares `NSAccessorySetupKitSupports`, Core Bluetooth only sees the accessories the user
chose in the picker: this mode doesn't suit an app that also scans for other Bluetooth devices. If your
app used Core Bluetooth before, see <doc:ChoosingARemote#Adopt-the-accessory-picker-in-an-app-that-used-Core-Bluetooth>.

**To show your own list of nearby remotes** (Core Bluetooth), add a usage description; the system shows it
the first time XRCKit uses Bluetooth:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Connects to your XRC remote.</string>
```

## Create the remote

Create one ``XRCRemote`` for the life of your app and keep it, for example in your `App`'s state, and
pass it to your views:

```swift
@main
struct MyApp: App {
    @State private var remote = XRCRemote()
    // ...
}
```

If the user chose a remote earlier, XRCKit connects to it right away and keeps reconnecting to it when it
comes back in range or wakes up; it never connects to another remote. Without a selection, creating it has
no effect on Bluetooth and shows no permission prompt. To connect only when your app decides, set
``XRCConfiguration/connectsAutomatically`` to false and call ``XRCRemote/start()``. See
<doc:StayingConnected>.

## Let the user choose a remote

With the system picker:

```swift
Button("Choose a remote") {
    Task {
        do throws(XRCError) {
            try await remote.select()
        } catch .selectionCancelled {
            // The user closed the picker; the previous selection, if any, is kept.
        } catch {
            print(error)
        }
    }
}
```

With your own list, see <doc:ChoosingARemote>.

## Show the state

``XRCRemote`` is `@Observable`:

```swift
switch remote.connectionState {
case .connected: Text("Connected to \(remote.selection?.name ?? "")")
case .connecting, .waitingForRemote: Text("Looking for your remote…")
default: Text("No remote")
}
```

``XRCConnectionState`` may gain cases in later versions: a `switch` over it needs a `default` case, or
`@unknown default` if you list every case. The same applies to ``XRCEvent/Kind`` and ``XRCError``.

## React to the button

Each call to ``XRCRemote/events(maximumAge:taps:)`` returns its own stream; consume it in a task tied to the
view or object that needs it:

```swift
.task {
    for await event in remote.events() {
        switch event.kind {
        case .buttonPressed: next()
        case .tap: next()
        default: break
        }
    }
}
```

## Make it vibrate

```swift
try await remote.vibrate()                                            // medium, 200 ms
try await remote.vibrate(.short)
try await remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
```

Commands return once the remote has accepted them, and throw ``XRCError``: for example
``XRCError/notConnected`` while the remote is away, or ``XRCError/unsupported(_:)`` if the remote's firmware
doesn't offer the feature (see <doc:FirmwareCompatibility>).

Patterns, the haptic chip's effects and the playback state are in ``XRCRemote/haptics``: see
<doc:UsingHaptics>.

When several remotes are around, ``XRCRemote/identify()`` lets the user check which one the app uses: it
shows the remote's name on its screen and pulses three times.

## Disconnect and forget

- ``XRCRemote/disconnect()`` disconnects at the user's request and stops reconnecting, but keeps the
  selection. The request is remembered: the next launch doesn't connect either, until
  ``XRCRemote/start()``.
- ``XRCRemote/pause()`` lets go of the remote for a while, without remembering it, and
  ``XRCRemote/resume()`` connects again.
- ``XRCRemote/forget()`` disconnects and forgets the remote. With the system picker, the remote is also
  removed from the system's accessories, for every app on the iPhone.

## UIKit

``XRCRemote`` uses the Observation framework, which UIKit can track too (for example with
`withObservationTracking`). Consume events in a `Task` that you cancel when the view controller goes
away.
