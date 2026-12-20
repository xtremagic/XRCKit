# Using Motion

Read the remote's accelerometer and gyroscope, and follow how it is tilted.

## Overview

``XRCRemote/motion`` gives the remote's readings and the orientation XRCKit computes from them. Nothing is
measured until you ask: start a stream, and stop it by cancelling its task.

```swift
// Reveal when the remote is turned face down.
for await orientation in remote.motion.orientationChanges() {
    if orientation.position == .faceDown && orientation.isStill { reveal() }
}
```

```swift
// Raw readings, for your own processing.
for await sample in remote.motion.accelerations() {
    process(sample.value, at: sample.receivedAt)
}
```

In SwiftUI, read ``XRCMotion/acceleration``, ``XRCMotion/rotationRate`` and ``XRCMotion/orientation``
while a stream runs: they hold the latest values.

## Axes and units

Values are expressed in the remote's own axes, like an iPhone's: with the remote's face (the side with its
screen) toward you and its top up, x points right, y toward the top, z out of the screen. Lying with its
screen toward the ceiling, the remote is face up and measures about +1 g on z.

| Sensor | Unit | Range of firmware 2.1.x | Resolution |
| --- | --- | --- | --- |
| Accelerometer | g (9.81 m/s²) | ±16 g | about 0.5 mg |
| Gyroscope | degrees per second | ±2000 °/s | 0.07 °/s |

- The accelerometer includes gravity: at rest it measures about 1 g pointing **away from the ground**.
  CoreMotion's `CMAcceleration` has the opposite sign.
- The gyroscope is positive for a counterclockwise rotation seen from the end of the axis.
- The remote sends values already converted to g and degrees per second; the chip's raw counts aren't
  available. ``XRCMotionSample/sensorValue`` keeps the values in the order the chip reports them, for
  diagnostics.
- On an XRC with a screen, the accelerometer's z (screen up and down) and y (upright) were checked; x
  follows from the chip's right-handed axes and wasn't measured. The gyroscope shares the chip and its
  axes. XRCKit 0.2 and earlier used axes measured on a prototype without a screen, whose z pointed out of
  the other side: face up and face down, and the left and right sides, were swapped.

## Rate and timing

Firmware 2.1.x reads its sensors between its other tasks: readings arrive **about 20 times per second,
irregularly**, with bursts and gaps (for example during a vibration). ``XRCMotion/accelerometerRate`` and
``XRCMotion/gyroscopeRate`` report the rate actually received over the last two seconds.

``XRCMotionSample/receivedAt`` is the time the iPhone received the reading. The remote doesn't timestamp
its readings: don't integrate them over time as if they were evenly spaced. An angle integrated from the
gyroscope drifts unless its offset at rest is removed; see <doc:DetectingTurns>.

## Orientation

``XRCOrientation`` describes how the remote is tilted relative to gravity:

- ``XRCOrientation/position``: face up, face down, upright, upside down, left side up, right side up, or
  undetermined;
- ``XRCOrientation/pitch`` and ``XRCOrientation/roll``, in degrees;
- ``XRCOrientation/isStill``: whether the remote has been still for a short time;
- ``XRCOrientation/up``: the direction away from the ground, in the remote's axes.

Turning the remote flat on a table (yaw) doesn't change the direction of gravity, so it changes neither
the position, the pitch nor the roll. The gyroscope **detects** that rotation: the component of
``XRCMotion/rotationRate`` along ``XRCOrientation/up`` is its speed, positive counterclockwise seen from
above. The remote has no compass (magnetometer): XRCKit never reports a heading. Its experimental turn
recognition (``XRCMotion/turns(settings:)``) and relative rotation (``XRCRotationTracker``) are described in
<doc:DetectingTurns>.

A position changes only when it is stable: it is entered within ``XRCOrientationSettings/enterAngle`` of
its axis, kept up to ``XRCOrientationSettings/exitAngle``, and held for
``XRCOrientationSettings/minimumDuration``. Between positions, or while the remote is shaken or falls,
the position is ``XRCOrientation/Position/undetermined``.

The defaults of ``XRCOrientationSettings`` are **provisional**: they will be calibrated on production
remotes and may change. Adjust them through ``XRCMotion/orientationSettings`` if your effect needs it; for
example, `minimumDuration = .zero` reacts on the first reading inside the angle.

## Saving energy

Each sensor is on while at least one stream needs it. Several streams share one Bluetooth subscription; the
subscription ends when the last stream ends, and resumes by itself after a reconnection.

- **On the remote**: switching a sensor off stops its reading and its Bluetooth notifications, which saves
  processing and radio time. The chip itself keeps measuring, because it recognizes taps: firmware 2.1.x
  can't turn it off.
- **On the iPhone**: fewer notifications mean fewer wake-ups of your app and less work.

Keep a stream only while your effect needs it.

## Background

XRCKit doesn't keep your app running in the background. With the `bluetooth-central` background mode, iOS
wakes your app for Bluetooth notifications, including motion readings; whether keeping a sensor on only for
that purpose is acceptable is a decision for your app and its review, not XRCKit's.

## States and errors

``XRCMotion/accelerometerState`` and ``XRCMotion/gyroscopeState`` tell where each sensor stands:
``XRCSensorState/off``, ``XRCSensorState/waiting`` (requested, no ready remote yet),
``XRCSensorState/starting``, ``XRCSensorState/on``, ``XRCSensorState/unsupported`` (the remote doesn't
offer it: see ``XRCFeature/accelerometer`` and ``XRCFeature/gyroscope``) and ``XRCSensorState/failed(_:)``.

After a failure XRCKit doesn't retry in a loop: starting a new stream tries again. A reading of the wrong
size or with a value that isn't finite is ignored.

## Topics

### Motion

- ``XRCMotion``
- ``XRCMotionSample``
- ``XRCMotionVector``
- ``XRCSensorState``

### Orientation

- ``XRCOrientation``
- ``XRCOrientationSettings``
