# ``XRCKit``

Use an XRC Bluetooth LE remote in your app: choose it, stay connected, receive button presses, make it
vibrate, show texts and images on its screen and follow its motion, including its turns (experimental).

## Overview

``XRCRemote`` represents the remote the user chose and its connection. Create one, keep it for as long as
your app needs the remote, and observe its properties from SwiftUI or UIKit.

XRCKit follows a few rules you can rely on:

- The user always chooses the remote explicitly. XRCKit never connects to a remote the user didn't choose,
  and never switches to another remote while the chosen one is away. Until a remote is chosen, creating an
  ``XRCRemote`` doesn't use Bluetooth or show a permission prompt.
- Once chosen, the remote is connected automatically, at each launch and after each loss, unless you turn
  ``XRCConfiguration/connectsAutomatically`` off.
- After a voluntary ``XRCRemote/disconnect()``, XRCKit doesn't reconnect, not even at the next launch,
  until you call ``XRCRemote/start()`` again.
- An event is delivered once, in order, and never replayed after a reconnection.

XRCKit works with remotes running firmware 2.1.x and with the 2.2 protocol. ``XRCRemote/device`` tells
what the connected remote offers; a feature it lacks is refused with ``XRCError/unsupported(_:)``.

To develop, test, preview or demo your app without a remote, use the XRCKitTesting product: its virtual
remotes run XRCKit's real engine, without Bluetooth. For a ready-made SwiftUI interface to a remote, the
example app's dashboard, use the optional XRCKitUI product (iOS); XRCKit doesn't depend on it.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:ChoosingARemote>
- <doc:StayingConnected>
- ``XRCRemote``
- ``XRCConfiguration``

### Selection

- ``XRCSelectionMode``
- ``XRCRemoteIdentity``
- ``XRCNearbyRemote``

### State

- ``XRCAvailability``
- ``XRCConnectionState``
- ``XRCDisconnection``

### Firmware and capabilities

- <doc:FirmwareCompatibility>
- ``XRCDeviceInfo``
- ``XRCFirmwareSupport``
- ``XRCCapabilities``
- ``XRCFeature``

### Events and commands

- <doc:EventsAndTiming>
- ``XRCEvent``
- ``XRCEventTime``
- ``XRCEventSequence``
- ``XRCTapMode``

### Haptics

- <doc:UsingHaptics>
- ``XRCHaptics``
- ``XRCHapticPattern``
- ``XRCVibration``
- ``XRCHapticStep``
- ``XRCHapticEffectStep``
- ``XRCHapticEffect``
- ``XRCHapticPlayback``
- ``XRCHapticDuration``
- ``XRCHapticCapabilities``

### Screen

- <doc:UsingTheScreen>
- <doc:UsingScreenImages>
- ``XRCScreen``
- ``XRCScreenText``
- ``XRCCardSuit``
- ``XRCScreenImage``
- ``XRCScreenImageSource``
- ``XRCScreenImageTransfer``
- ``XRCScreenContent``

### Motion

- <doc:UsingMotion>
- ``XRCMotion``
- ``XRCMotionSample``
- ``XRCMotionVector``
- ``XRCOrientation``
- ``XRCOrientationSettings``
- ``XRCSensorState``

### Turns (experimental)

- <doc:DetectingTurns>
- ``XRCTurn``
- ``XRCTurnSettings``
- ``XRCTurnDetector``
- ``XRCRotationTracker``

### Errors

- ``XRCError``
