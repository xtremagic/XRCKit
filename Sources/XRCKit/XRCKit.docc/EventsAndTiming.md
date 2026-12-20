# Events and Timing

Know what event streams guarantee, and what they can't.

## Overview

An ``XRCEvent`` says what happened (``XRCEvent/kind``) and when XRCKit received it
(``XRCEvent/receivedAt``). Depending on the remote's firmware it can also say when it physically happened
(``XRCEvent/occurredAt``) and how the remote numbered it (``XRCEvent/sequence``); see
<doc:FirmwareCompatibility>. Most apps need only the kind:

```swift
for await event in remote.events() {
    switch event.kind {
    case .buttonPressed: next()
    case .doubleTap: previous()
    default: break
    }
}
```

## Independent streams

Each call to ``XRCRemote/events(maximumAge:taps:)`` creates a new stream, with its own options. Every
stream receives every event, in the order received, from the moment it is created; a stream doesn't
receive events from before its creation. Cancelling the task that consumes a stream ends that stream only.
A stream keeps at most the 32 most recent events it hasn't delivered yet.

## States are not events

- When XRCKit connects or reconnects, it reads the current state of the button and the magnet into
  ``XRCRemote/isButtonPressed`` and ``XRCRemote/isMagnetDetected`` without emitting an event.
- A state XRCKit doesn't know is `nil`, never a guess.
- The button and the magnet produce an event only when their state changes. If the button was already
  held when the connection was made, the first event can be ``XRCEvent/Kind/buttonReleased``.
- Taps and double taps are gestures, not states: see <doc:EventsAndTiming#Taps-and-double-taps>.

## Taps and double taps

The remote's accelerometer chip recognizes taps and double taps. It reports the first touch of a double
tap as a tap at once, before it knows whether a second touch will follow, then reports the double tap at
the second touch. Firmware 2.1.x relays both. Each stream chooses how to deliver them with ``XRCTapMode``:

- ``XRCTapMode/exclusive`` (the default): one event per gesture. A double tap is delivered alone, as soon
  as it is received. A tap is held until XRCKit is sure it isn't the start of a double tap: about 350 ms
  after its reception. Use it when a tap and a double tap trigger different actions.
- ``XRCTapMode/immediate``: taps and double taps as the remote reports them, without delay. A double tap
  then arrives after a tap for its first touch. Use it when the first touch must react at once, or when a
  tap and a double tap mean the same thing to your app.

```swift
for await event in remote.events(taps: .immediate) {
    if event.kind == .tap || event.kind == .doubleTap { arm() }
}
```

What the exclusive mode guarantees, and what it doesn't:

- Only the remote recognizes double taps. Two taps reported separately stay two taps, however close:
  XRCKit never makes up a double tap.
- A second touch the remote doesn't recognize leaves a tap: XRCKit can't see a touch the remote didn't
  report.
- A triple tap is reported by firmware 2.1.x as a tap, a double tap and a tap: you receive a double tap,
  then a tap.
- The button, the magnet and every other event are never delayed. A tap can therefore reach your code
  after a button event received later; ``XRCEvent/receivedAt`` keeps the true order.
- ``XRCEvent/receivedAt`` stays the reception time of the tap, not the time it was delivered. The hold
  isn't counted in the event's age for `maximumAge`; any further delay is, so a tap released late (for
  example after your app was suspended) is dropped like any late event.
- A tap still held when the connection ends is dropped; nothing is replayed after a reconnection.
- If the double tap reaches the device more than the window after its tap (an unusual Bluetooth delay),
  the tap has already been delivered: you receive both. The reception time is taken when Core Bluetooth
  delivers the notification on the main thread: a main thread blocked for long has the same effect.

The window is provisional. It was chosen from the remote's settings and from measurements on a prototype,
and will be checked on the final hardware. A remote that reports exclusive gestures itself (a capability of
the 2.2 protocol) needs no window: XRCKit then delivers its taps at once in both modes.

## No duplicates, no replay

- Nothing that happened while the remote was disconnected is delivered. A remote that restarted starts
  afresh.
- Changes notified while the connection is being prepared are applied after the initial state, in order.
- When the remote numbers its events (firmware 2.2), a notification received twice, or older than one
  already received, is ignored, and ``XRCEventSequence/missedBefore`` counts the events lost just before.
  After a loss, a button or magnet event is delivered even if the state doesn't change: for example a
  ``XRCEvent/Kind/buttonReleased`` whose press was lost.
  Firmware 2.1.x doesn't number its events: Bluetooth delivers notifications in order, without loss or
  duplication, while the connection lasts, but XRCKit can't check it.

## Late events

An event that reaches your code late is often worse than no event. By default, a stream drops an event
known to be more than one second old when your code reads it. Pass another duration, or `nil` to keep
every event:

```swift
for await event in remote.events(maximumAge: .milliseconds(300)) { … }
```

How the age is measured:

- With a physical time (``XRCEvent/occurredAt``), from the latest instant the event can have happened:
  an event is dropped only when it is certainly too old.
- Without one, from ``XRCEvent/receivedAt``, when Core Bluetooth delivered the notification to XRCKit. This
  doesn't include the time before: the connection interval, the system's delivery, a busy main thread, or a
  firmware 2.1.x remote busy playing a vibration. If the system holds notifications while your app is
  suspended and delivers them when it resumes, those events arrive with an age close to zero. If a late
  event would be harmful in your app, also check that your app is active, or compare the state
  properties with what you expect.
- The states are always updated, even when the event is dropped.
