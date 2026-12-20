# Staying Connected

Understand when XRCKit connects to the chosen remote, how to let go of it, and how to share it with other
apps and devices.

## Overview

Once the user has chosen a remote, XRCKit keeps it connected without your app doing anything:

- **At launch.** Creating an ``XRCRemote`` that remembers a remote starts connecting to it, on the next turn
  of the main actor. The system picker is never shown, and no other remote is ever connected.
- **When the remote comes back.** If the remote is away, off, asleep or busy with another device, XRCKit
  leaves a connection request with the system, which completes as soon as the remote advertises again.
  XRCKit doesn't scan meanwhile. ``XRCRemote/connectionState`` is ``XRCConnectionState/waitingForRemote``.
- **After a loss.** A lost connection is retried at once, then with growing delays, up to 10 seconds,
  while the system can't reach the remote.
- **When Bluetooth comes back on.** XRCKit asks for the connection again as soon as Bluetooth is available.

XRCKit can't tell why a remote is unreachable: it may be out of range, switched off, asleep, or connected to
another device. An XRC remote goes to sleep a few minutes after its last connection ends; pressing its button
or bringing a magnet near it wakes it up (firmware 2.1.x).

## Connect only when your app decides

To connect only when your app asks, turn the automatic connection off and call ``XRCRemote/start()``:

```swift
var configuration = XRCConfiguration()
configuration.connectsAutomatically = false
let remote = XRCRemote(configuration: configuration)
// Later, when the remote is needed:
remote.start()
```

## Disconnect, pause and forget

Three calls stop the connection, with different memories:

| Call | When to use it | Remembered at the next launch | Undone by |
| --- | --- | --- | --- |
| ``XRCRemote/disconnect()`` | The user asks to disconnect | Yes: no automatic connection | ``XRCRemote/start()``, a new selection |
| ``XRCRemote/pause()`` | Your app lets go of the remote on its own | No | ``XRCRemote/resume()``, ``XRCRemote/start()`` |
| ``XRCRemote/forget()`` | The user no longer wants this remote | The remote is forgotten | A new selection |

A lost connection, the end of the app or a Bluetooth outage is never taken as a disconnection request.
``XRCRemote/resume()`` never overrides ``XRCRemote/disconnect()``: after a disconnection request, only
``XRCRemote/start()`` connects again. Call ``XRCRemote/start()`` when the user asks to connect.

## Share the remote with other apps and devices

An XRC remote accepts one Bluetooth connection at a time and stops advertising while it is connected.

**Several apps on one iPhone** share the same link: the system lets each app connect to a remote that
another app of the iPhone is connected to, and canceling one app's connection doesn't end the link while
another app is connected. The remote then stays connected and doesn't go to sleep. Commands from several
apps aren't coordinated: two apps shouldn't drive the remote at the same time.

**Several iPhones** don't share: the first one that connects keeps the remote. The other's request completes
only once the remote is free and advertises again.

**An app in the background keeps its connection.** Without the `bluetooth-central` background mode, Core
Bluetooth keeps the connection of a suspended app and delivers what happened only when the app comes back.
Such an app holds the remote for nothing: the remote stays awake, and another iPhone can't connect. If your
app doesn't use the remote in the background, let go of it there with ``XRCRemote/pause()``:

```swift
@Environment(\.scenePhase) private var scenePhase

// ...
.onChange(of: scenePhase) { _, phase in
    switch phase {
    case .background: remote.pause()
    case .active: remote.resume()
    default: break
    }
}
```

The remote then disconnects when your app goes to the background and reconnects when it comes back, which
takes a moment. A firmware 2.1.x remote clears its screen when it is disconnected.

If your app uses the remote in the background, declare the `bluetooth-central` background mode and keep the
connection. ``XRCConfiguration/restoresConnectionInBackground`` additionally lets the system relaunch your
app for a Bluetooth event after it terminated it; the system doesn't relaunch an app the user force-quit.

## Energy

Waiting for the remote costs little: XRCKit doesn't scan, and the system completes the pending connection
request. A connected remote, on the other hand, stays awake. Let go of the remote when your app doesn't need
it: ``XRCRemote/pause()`` while your app isn't used, ``XRCRemote/disconnect()`` at the user's request.

## Limits

- The remote's identifier is specific to each iPhone, and the system may assign a new one, for example when
  the user removes the accessory. XRCKit then keeps waiting for the remembered identifier: let the user
  choose the remote again.
- In AccessorySetupKit mode, a remote the user removed in Settings is forgotten.
- XRCKit doesn't coordinate apps with each other: each app decides when to let go of the remote.
