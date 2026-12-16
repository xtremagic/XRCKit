# Firmware Compatibility

Which firmware XRCKit works with, and what each one guarantees.

## Overview

XRCKit detects the remote's protocol each time it connects, and describes the result in
``XRCRemote/device``:

```swift
if let device = remote.device {
    print(device.firmwareVersion ?? "unknown version", device.support)
    if device.capabilities.supports(.screenText) { … }
    if device.isUpdateRecommended { … }   // suggest updating with the official XRC app
}
```

A command that needs a feature the remote doesn't offer throws ``XRCError/unsupported(_:)``. A firmware
XRCKit can't use at all stays connected, reports ``XRCFirmwareSupport/unsupported``, refuses commands with
``XRCError/incompatibleFirmware``, and delivers no event.

## Supported firmware

| Firmware | Support | Notes |
| --- | --- | --- |
| 2.1.2 | ``XRCFirmwareSupport/verified`` | The reference. Protocol checked against the firmware source and simulated in XRCKit's tests. Validation on hardware is in progress. |
| Other 2.1.x (2.1.1, the first 2.1 build) | ``XRCFirmwareSupport/assumedCompatible`` | Same protocol, not checked one by one. The first 2.1 build doesn't report its version and has no screen image. |
| Protocol 2.2 | ``XRCFirmwareSupport/assumedCompatible`` | Supported by XRCKit; no firmware implements it yet. Minor versions above 2.2 are accepted. |
| Anything else, or protocol 3 and later | ``XRCFirmwareSupport/unsupported`` | Update XRCKit or the firmware. |

On firmware 2.1.x, ``XRCDeviceInfo/isUpdateRecommended`` is true: the remote works, but with the weaker
guarantees below, and that firmware accepts unsigned firmware updates.

## Guarantees by firmware

| | 2.1.x | 2.2 |
| --- | --- | --- |
| Button, magnet, tap, double tap | Yes | Yes |
| Initial state of the button and magnet | Known only if the remote reported it pressed or present since it started; otherwise `nil` until it changes | Always known |
| Events numbered (``XRCEvent/sequence``) | No: lost or duplicated notifications can't be detected | Yes |
| Physical time (``XRCEvent/occurredAt``) | No | Not yet: requires clock synchronization, planned |
| Button while the remote vibrates | Reported after the vibration ends: the firmware is busy meanwhile | Reported during the vibration |
| Taps while the remote vibrates | Ignored by the firmware | Ignored by the firmware |
| First touch of a double tap | Reported as a tap: held by XRCKit in ``XRCTapMode/exclusive`` | The same, unless the remote reports exclusive gestures itself |
| Name | `XRC` for every remote | `XRC-` and four characters, different for each remote |
| Pointing at a remote before connecting (``XRCNearbyRemote/isButtonHeld``) | No | Yes |
| ``XRCRemote/identify()`` | Yes: name on screen, three pulses | Yes, the same way |
| Screen text (``XRCRemote/showText(_:)``) | Yes; drawn after a vibration ends; a flooded remote can drop a command without reporting it | Yes |
| What the screen shows | Never reported | Never reported |
| Accelerometer and gyroscope (``XRCRemote/motion``) | Yes, about 20 readings per second, irregular, timed on reception | Yes, when the remote declares them in its capabilities |
| Turning the motion chip off | No: it keeps measuring for taps; switching a sensor off stops its readings and notifications | The same |

XRCKit never makes up what a firmware doesn't report: no time, no sequence number, no initial state.

## Firmware 2.1.x in detail

- The remote starts with its inputs at "released, no magnet" whatever their real state, and reports a
  change only when it sees one. XRCKit therefore trusts a state read as pressed or present, and leaves a
  state read as released or absent unknown (`nil`) until the next change. A button held when the remote
  wakes up, or a magnet present when it starts, stays unknown until released and pressed again, or
  removed and brought back.
- A tap is reported once, as it happens. Taps aren't stored: they are never replayed. The first touch of
  a double tap is reported as a tap: see <doc:EventsAndTiming#Taps-and-double-taps>.
- Recognition depends on the strength of the touches: a light second touch may not be recognized, which
  leaves a tap. On a hard surface, the remote's rebound can be recognized as a second touch. These limits
  were seen on a prototype and will be checked on the final hardware.
- While the remote plays a vibration, its firmware doesn't read the button: a press during a vibration
  reaches the app after the vibration, with a short reception age. Keep vibrations short when the button
  matters.
