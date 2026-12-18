# Choosing a Remote

Understand the two selection modes and when XRCKit uses each one.

## Overview

Several XRC remotes can be nearby, and other apps may use them. XRCKit therefore never chooses a remote
by itself: the user picks one, and XRCKit remembers that choice.

``XRCConfiguration/selectionMode`` decides how the user picks it:

| Mode | How the user chooses | Bluetooth permission |
| --- | --- | --- |
| ``XRCSelectionMode/accessorySetupKit`` | The system accessory picker, ``XRCRemote/select()`` | None: the picker grants access to the chosen remote only |
| ``XRCSelectionMode/coreBluetooth`` | Your own list, ``XRCRemote/nearbyRemotes()`` and ``XRCRemote/select(_:)`` | The system Bluetooth prompt, the first time XRCKit uses Bluetooth |
| ``XRCSelectionMode/automatic`` (default) | The first if your Info.plist declares `NSAccessorySetupKitSupports` with `Bluetooth`, the second otherwise | — |

The mode is resolved when you create the ``XRCRemote`` and is available as
``XRCRemote/selectionMode``. Calling a method of the other mode throws ``XRCError/wrongSelectionMode``.

## Adopt the accessory picker in an app that used Core Bluetooth

If your app used Core Bluetooth before, users have already granted it the Bluetooth permission at the
system prompt. AccessorySetupKit doesn't show its picker while a Bluetooth manager holding that permission
is active in the app: ``XRCRemote/select()`` would fail with ``XRCError/selectionFailed``. XRCKit therefore
stops using Bluetooth while the picker is open:

- A connected remote is disconnected while the picker is open. If the user closes the picker, XRCKit
  connects to it again, unless the app called ``XRCRemote/disconnect()`` or ``XRCRemote/pause()``
  meanwhile.
- A remote chosen while the app is paused is connected at ``XRCRemote/resume()``.
- Nothing changes for an app that never had this permission: its connection stays up while the picker is
  open.

The remote's screen may be cleared when it is disconnected (firmware 2.1.1 and later): show your content
again after a cancelled picker if needed. Other ``XRCRemote`` instances of the app keep using Bluetooth:
with this permission, show the picker while only one instance is in use.

AccessorySetupKit refuses its picker for other reasons too, for example while the app isn't in the
foreground: ``XRCError/selectionFailed`` doesn't tell them apart. With
``XRCConfiguration/isLoggingEnabled``, the system's error (domain, code and description) is logged when
the picker can't be shown or fails.

## Use your own list

``XRCRemote/nearbyRemotes()`` scans while you consume it and yields the remotes in range, strongest
signal first. When several remotes are close, ask the user to hold their remote's button down:
``XRCNearbyRemote/isButtonHeld`` becomes true for that remote (firmware 2.2). With firmware 2.1.x every
remote is named `XRC` and doesn't report a held button: connect, then use ``XRCRemote/identify()`` to
confirm the choice.

```swift
.task {
    for await remotes in remote.nearbyRemotes() {
        nearby = remotes
    }
}
```

```swift
Button(candidate.name) {
    Task { try? await remote.select(candidate) }
}
```

Selecting ends the scan, releases the previous remote if there was one, and connects to the new one.

## What XRCKit remembers

The selection is stored on the device (in `UserDefaults` for the Core Bluetooth mode, by the system for
the accessory picker) and survives relaunches. The identifier is specific to this device: the same
remote has a different identifier on another iPhone.

If the user removes the remote from the system's accessories (Settings), XRCKit forgets it. Conversely,
``XRCRemote/forget()`` in AccessorySetupKit mode removes the remote from the system's accessories, for
every app on the iPhone that uses it; the system may ask the user to confirm.

Whether XRCKit connects to the remembered remote by itself is described in <doc:StayingConnected>.

## Use several remotes at once

Create one ``XRCRemote`` per remote, each with its own ``XRCConfiguration/selectionKey``, so that each
remembers its own selection:

```swift
var left = XRCConfiguration()
left.selectionKey = "left"
var right = XRCConfiguration()
right.selectionKey = "right"
let leftRemote = XRCRemote(configuration: left)
let rightRemote = XRCRemote(configuration: right)
```

Each ``XRCRemote`` connects only to the remote it selected. XRCKit doesn't stop two of them from selecting
the same remote: let the user choose a different remote for each.
