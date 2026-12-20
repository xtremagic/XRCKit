# What a virtual remote reproduces

The behaviors a virtual remote models, where they come from, and what a simulation can't tell you.

## Overview

A virtual remote implements the remote's side of the Bluetooth protocol: the same services and
characteristics, the same bytes, the same notifications. Its behavior follows the source of firmware
2.1.2. It never uses XRCKit's own encoders to answer XRCKit, so a mistake in XRCKit's encoding shows up as
a difference instead of being mirrored.

### Firmware profiles

- term ``XRCVirtualFirmware/v2_1_2``: The released firmware. Its behaviors come from its source code.
- term ``XRCVirtualFirmware/v2_1_x(version:)``: Another 2.1.x build reporting its version: the same
  behaviors as 2.1.2, with a version XRCKit wasn't checked against.
- term ``XRCVirtualFirmware/v2_1_firstBuild``: The first 2.1 build: no version, no screen images.
- term ``XRCVirtualFirmware/experimental2_2(version:features:)``: The draft 2.2 protocol. No 2.2 firmware
  exists yet: this profile is never a validation of any hardware.
- term ``XRCVirtualFirmware/unrecognized``: A remote whose protocol XRCKit doesn't know.

### Firmware 2.1.2 behaviors

- Input states are unknown until they change: the firmware starts from "released" at boot, whatever the
  button and the magnet do, so XRCKit trusts only a press or a detection.
- Events carry the time of reception, not the time of the press.
- A double tap is reported as a tap, then a double tap.
- While the motor runs, the firmware's loop waits:
  - taps are lost: the accelerometer's interrupts are off;
  - a button or magnet change is reported once, at the end, with the state at that moment: a click made
    during a vibration is lost;
  - no motion reading is sent;
  - commands (screen texts and images, haptics, motion subscriptions) wait in a queue of 10; the others
    are lost without an error, and ``XRCVirtualRemote/droppedCommands`` lists them.
- A vibration lasts 20 ms more than requested: the firmware adds a last step.
- The screen is cleared and the image reception restarts when the remote sees the app disconnect. When it
  doesn't (iOS keeps the link open for another app), a transfer cut in the middle leaves bytes in its
  buffer, even after the app restarts: XRCKit starts each session's first image with an empty write, which
  empties it.
- Effect 118 never ends: on 2.1.x the remote stops responding until it is turned off.

### Choices you can change

- ``XRCVirtualRemote/undocumentedEffectDuration``: the length of library effects whose length isn't
  documented (an estimate, reported as such in ``XRCVirtualHapticPlayback/Length``).
- ``XRCVirtualRemote/playbackEnd``: when a playback ends: after its length, at once, or when you call
  ``XRCVirtualRemote/finishPlayback()``.
- ``XRCVirtualRemote/motionRate``, ``XRCVirtualRemote/signalStrength``.
- ``XRCVirtualRemote/Faults``: refusals, delays and losses, including the two ways an empty write could
  fail on a real iPhone (refused, or never answered), which no hardware test has settled yet.

### What a simulation keeps

A virtual remote records what it receives so that tests can check it: ``XRCVirtualRemote/playbacks``,
``XRCVirtualScreen/history``, ``XRCVirtualRemote/refusals`` and the commands it was sent. These records
grow with every command, by a few hundred bytes for a vibration or a screen write, and are freed with the
simulator. Motion readings aren't recorded. An app that runs a simulation for hours, such as a demo, can
forget them with ``XRCSimulator/clearHistory()`` (every remote) or ``XRCVirtualRemote/clearHistory()`` (one
remote). Only the records go: connections, inputs, the playback in progress, the screen's current content,
an image received in part and the commands waiting stay as they were.

```swift
simulator.clearHistory()
#expect(virtualRemote.screen.history == [virtualRemote.screen.content])   // if something was drawn
```

### What a simulation doesn't tell you

- How a vibration feels, how bright the screen is, how the remote's font draws a text.
- Radio conditions, real Bluetooth timings, the iOS Bluetooth stack and the system's permission prompt.
- The system accessory picker's own rules: the virtual picker answers with
  ``XRCSimulator/pickerResponse`` and never refuses to open.
- Behaviors of the firmware not visible in its source, such as the motor's real response time or the
  sensor's real noise.
- Firmware updates: they are not simulated.
- Where the simulation shares code with XRCKit: the virtual screen reads image pixels with
  `XRCScreenImage`, checked against hand-written reference images; everything the remote sends and
  decodes is written separately from the firmware's source, and checked against XRCKit's codecs.

Test on a real remote before you release.
