# Detecting Turns

Recognize quarter and half turns of the remote, and follow how far it has turned. Experimental.

## Overview

> Important: Turn recognition and relative rotation are **experimental**. Their thresholds come from one
> calibration campaign: 53 recorded gestures, made by one person with one remote (firmware 2.1.2), with
> about 19 gyroscope readings per second. They haven't been validated independently yet, and may change in
> any 0.x release.

Turning the remote flat, on a table or held level, doesn't change its tilt: only the gyroscope sees it.
XRCKit offers two experimental tools built on the gyroscope's speed around the vertical:

- ``XRCMotion/turns(settings:)`` and ``XRCTurnDetector`` recognize **turns**: one ``XRCTurn`` per gesture,
  with its direction, its angle and its size (quarter or half), reported shortly after the remote stops.
- ``XRCRotationTracker`` follows the **angle** turned since a reference you set, continuously.

```swift
for await turn in remote.motion.turns() {
    switch (turn.size, turn.direction) {
    case (.quarter, .clockwise): nextCard()
    case (.quarter, .counterclockwise): previousCard()
    case (.half, _): reveal()
    default: break
    }
}
```

The stream turns on the accelerometer and the gyroscope, like ``XRCMotion/accelerations()`` and
``XRCMotion/rotationRates()``, and turns them off when it ends. Each stream has its own detector; a turn
interrupted by a disconnection isn't reported.

## Choosing settings

``XRCTurnSettings`` has three presets. With the calibration's 47 usable gestures, replayed exactly:

| Preset | Recognizes | Quarter and half turns | 30° turns | False triggers | Reported after the turn |
| --- | --- | --- | --- | --- | --- |
| ``XRCTurnSettings/standard`` (default) | turns from 60° | 16 of 16 | ignored | 0 of 23 | about 110 ms |
| ``XRCTurnSettings/strict`` | turns from 70°, flatter | 16 of 16 | ignored | 0 of 23 | about 170 ms |
| ``XRCTurnSettings/sensitive`` | turns from 20° | 16 of 16 | 4 of 8 | 0 of 23 | about 130 ms |

False triggers were counted over 10 sideways slides, 10 ordinary handlings (picking the remote up, passing it
from hand to hand, pocketing it…) and 3 rests of 10 seconds. No preset ever reported a turn in the wrong
direction; Sensitive reported one of the 24 turns twice. With the thresholds used before calibration, only 10 of the 16 quarter and half turns were
recognized.

- Use **Standard** for quarter and half turns as gestures: it ignores small twists and handling.
- Use **Strict** where handling is frequent and an unwanted trigger costs more than a missed one.
- Use **Sensitive** to react to small turns. Turns made slowly with pauses are missed: the speed drops
  between movements, and each piece is too small. Expect about half of 30° turns, depending on the hand.

You can adjust any threshold from a preset:

```swift
var settings = XRCTurnSettings.standard
settings.minimumAngle = 75
for await turn in remote.motion.turns(settings: settings) { … }
```

## How turns are recognized

The detector projects each gyroscope reading on the vertical given by the accelerometer. A turn starts when
that speed exceeds ``XRCTurnSettings/startRate`` and ends when it stays below ``XRCTurnSettings/endRate``
for ``XRCTurnSettings/endHold``, or reverses. The angle is the speed integrated over the turn, using the
readings' reception times. The turn is reported if its angle, peak speed, duration and **flatness** (the
share of the rotation around the vertical, which rejects tilts and wrist rolls) pass the settings' limits.
After a turn, nothing starts for ``XRCTurnSettings/refractory``: the hand's way back isn't a turn.

Turns are best recognized with the remote flat, screen up or down, or held level. The angle is an estimate:
a few degrees off, more for very fast turns, which only a few readings describe.

## Following the angle

``XRCRotationTracker`` integrates the speed around the vertical into an angle relative to the moment you
call ``XRCRotationTracker/reset()``. The remote has no compass: this is never a heading. Feed it every
reading of both sensors:

```swift
@MainActor @Observable
final class TurnDial {
    private(set) var angle = 0.0                      // degrees since 0°, positive clockwise
    @ObservationIgnored private var tracker = XRCRotationTracker()
    @ObservationIgnored private var zeroed = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    func start(_ motion: XRCMotion) {
        let accelerations = motion.accelerations()
        let rotations = motion.rotationRates()
        tasks = [
            Task { for await sample in accelerations { self.tracker.acceleration(sample) } },
            Task { for await sample in rotations { self.update(sample) } },
        ]
    }

    func stop() {
        for task in tasks { task.cancel() }   // the sensors go off with the last stream
        tasks = []
    }

    private func update(_ sample: XRCMotionSample) {
        tracker.rotationRate(sample)
        if tracker.isCalibrated, !zeroed {      // still for a second: 0° is here
            tracker.reset()
            zeroed = true
        }
        angle = tracker.angle
    }
}
```

A real remote's gyroscope reads a few degrees per second at rest. Each time the remote stays still for a
second, the tracker measures that offset and removes it (``XRCRotationTracker/isCalibrated``). In the
calibration, the angle then drifted by a few degrees per minute at rest (median about 4° per minute),
against about 3° per second without the offset removed. A slow turn below about 3° per second at rest isn't
followed, and a gap in the readings (``XRCRotationTracker/interruptions``) loses the angle turned during it.

## Topics

### Turns

- ``XRCMotion/turns(settings:)``
- ``XRCTurn``
- ``XRCTurnSettings``
- ``XRCTurnDetector``

### Relative rotation

- ``XRCRotationTracker``
