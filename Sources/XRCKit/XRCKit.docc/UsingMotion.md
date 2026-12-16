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

Values are expressed in the remote's own axes, like an iPhone's: with the remote's face toward you and its
top up, x points right, y toward the top, z out of the face.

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
- The axes were measured on a prototype for the accelerometer; the gyroscope shares the chip and is
  assumed to use the same axes. Both are to be confirmed on production remotes.

## Rate and timing

Firmware 2.1.x reads its sensors between its other tasks: readings arrive **about 20 times per second,
irregularly**, with bursts and gaps (for example during a vibration). ``XRCMotion/accelerometerRate`` and
``XRCMotion/gyroscopeRate`` report the rate actually received over the last two seconds.

``XRCMotionSample/receivedAt`` is the time the iPhone received the reading. The remote doesn't timestamp
its readings: don't integrate them over time as if they were evenly spaced, and don't compute a heading by
integrating the gyroscope, which would drift.

## Orientation

``XRCOrientation`` describes how the remote is tilted relative to gravity:

- ``XRCOrientation/position``: face up, face down, upright, upside down, left side up, right side up, or
  undetermined;
- ``XRCOrientation/pitch`` and ``XRCOrientation/roll``, in degrees;
- ``XRCOrientation/isStill``: whether the remote has been still for a short time;
- ``XRCOrientation/up``: the direction away from the ground, in the remote's axes.

The remote has no compass: XRCKit never reports a heading. Turning the remote flat on a table changes
nothing.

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
