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
| 2.1.2 | ``XRCFirmwareSupport/verified`` | The reference. Protocol checked against the firmware source and simulated in XRCKit's tests. On a prototype remote: selection, connection, reconnection, automatic connection, button, magnet, taps as the firmware reports them, vibrations, `identify()`, background use, and motion (axes, readings, tilt, turns) checked; the double-tap handling, haptic patterns, screen texts and images not yet. |
| Other 2.1.x (2.1.1, the first 2.1 build) | ``XRCFirmwareSupport/assumedCompatible`` | Same protocol, not checked one by one. The first 2.1 build doesn't report its version and has no screen image. |
| Protocol 2.2 | ``XRCFirmwareSupport/assumedCompatible`` | Supported by XRCKit; no firmware implements it yet. Minor versions above 2.2 are accepted. |
| Anything else, or protocol 3 and later | ``XRCFirmwareSupport/unsupported`` | Update XRCKit or the firmware. |

On firmware 2.1.x, ``XRCDeviceInfo/isUpdateRecommended`` is true: the remote works, but with the weaker
guarantees below, and that firmware accepts unsigned firmware updates.

XRCKitTesting offers a virtual remote for each row: 2.1.2, the first 2.1 build, an experimental 2.2 and an
unrecognized firmware. The 2.2 profile follows the protocol draft: no firmware implements it, so it
validates nothing on hardware.

## Guarantees by firmware

| | 2.1.x | 2.2 |
| --- | --- | --- |
| Button, magnet, tap, double tap | Yes | Yes |
| Initial state of the button and magnet | Known only if the remote reported it pressed or present since it started; otherwise `nil` until it changes | Always known |
| Events numbered (``XRCEvent/sequence``) | No: lost or duplicated notifications can't be detected | Yes |
| Physical time (``XRCEvent/occurredAt``) | No | Not yet: requires clock synchronization, planned |
| Vibrations and patterns (``XRCRemote/haptics``) | Yes; vibration steps without pauses, and the chip's effects with silent waits | Yes |
| Silent pauses in vibration steps (``XRCFeature/vibrationPauses``) | No: the lowest level still vibrates; such patterns are refused | When the remote declares them (Capabilities bit 13) |
| End of a playback | Reported (Play Haptic notification); a weak 20 ms pulse ends vibration steps | Reported |
| Commands during a vibration | Accepted, then handled after it: XRCKit refuses haptics meanwhile and holds screen texts | Refused by the remote (busy) |
| Button while the remote vibrates | Reported after the vibration ends: the firmware is busy meanwhile | Reported during the vibration |
| Taps while the remote vibrates | Ignored by the firmware | Ignored by the firmware |
| First touch of a double tap | Reported as a tap: held by XRCKit in ``XRCTapMode/exclusive`` | The same, unless the remote reports exclusive gestures itself |
| Name | `XRC` for every remote | `XRC-` and four characters, different for each remote |
| Pointing at a remote before connecting (``XRCNearbyRemote/isButtonHeld``) | No | Yes |
| ``XRCRemote/identify()`` | Yes: name on screen, three pulses | Yes, the same way |
| Screen text (``XRCRemote/showText(_:)``) | Yes; drawn after a vibration ends; a flooded remote can drop a command without reporting it | Yes |
| Screen images (``XRCScreen/show(_:)-(XRCScreenImage)``) | 2.1.1 and later; drawn once all 1024 bytes are received, after a vibration ends; an incomplete image is never drawn | Yes, when the remote declares them (Capabilities bit 7) |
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
- While the remote plays a vibration, its firmware handles nothing else: commands written meanwhile wait in
  a small queue (about ten messages, dropped silently when it is full) and run after it, late. XRCKit
  therefore refuses new haptics until the remote reports the end of the playback, holds screen texts, and
  never queues anything itself.
- The remote keeps the last effect sequence it received, even across sleep. XRCKit always writes the whole
  sequence before playing it, so the remote never plays what another app left.
- Vibration steps end with a weak 20 ms pulse, and the lowest strength level still vibrates: no silent
  pause can be expressed. Library effects and their waits are not affected. The drive amplitudes the
  firmware asks of the motor (nominal, not measured):

  | Strength | Drive amplitude |
  | --- | --- |
  | (lowest level, never sent by XRCKit) | 100 of 255, about 39 % |
  | ``XRCVibration/Strength/light`` | 150 of 255, about 59 % |
  | ``XRCVibration/Strength/medium`` | 200 of 255, about 78 % |
  | ``XRCVibration/Strength/strong`` | 250 of 255, about 98 % |

  The final 20 ms pulse plays at the lowest level. A pattern of vibration steps lasts at most 64 s (50
  slots of 1.28 s), during which the remote handles nothing else.
- No command can stop a playback. Effect 118 of the chip's library would play until the remote loses
  power, which is why XRCKit never sends it.
- Screen images (2.1.1 and later): the remote appends each write to a 1024-byte buffer and draws the image
  when the buffer is full. It reports nothing: neither the drawing, nor a write it discards. An empty write
  empties the buffer, and so does the end of a connection; a write that would overflow the buffer is
  dropped and empties it. XRCKit sends the bytes in order, one acknowledged write at a time. It starts
  with an empty write before the first image of each ``XRCRemote`` (an earlier run of the app may have
  been stopped midway, and the remote may not have seen it go) and after an image to the same remote was
  stopped midway, even across reconnections (closing a connection on the iPhone doesn't prove the
  remote's link dropped), so that pieces of two images are never mixed. Whether iOS sends an empty write
  hasn't been verified on a remote yet:
  - if the remote refuses the first one, XRCKit sends the image anyway; it is garbled if the buffer held
    leftover bytes, and the next image tries a reset again;
  - if one gets no answer, that image fails with ``XRCError/timedOut`` and the connection closes, which
    empties the buffer; later images to that remote are sent without a reset;
  - if the remote refuses one after an image stopped midway, each later image to that remote fails with the
    same error until the app restarts, rather than be garbled.

  Texts and images use separate characteristics, but the drawing goes through the same small command queue
  as every command: firmware 2.1.x keeps 10 commands while a vibration plays and loses the others without
  an error.
