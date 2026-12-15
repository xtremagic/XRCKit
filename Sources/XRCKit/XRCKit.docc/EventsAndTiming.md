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

Each call to ``XRCRemote/events(maximumAge:)`` creates a new stream. Every stream receives every event,
in order, from the moment it is created; a stream doesn't receive events from before its creation.
Cancelling the task that consumes a stream ends that stream only. A stream keeps at most the 32 most
recent events it hasn't delivered yet.

## States are not events

- When XRCKit connects or reconnects, it reads the current state of the button and the magnet into
  ``XRCRemote/isButtonPressed`` and ``XRCRemote/isMagnetDetected`` without emitting an event.
- A state XRCKit doesn't know is `nil`, never a guess.
- The button and the magnet produce an event only when their state changes. If the button was already
  held when the connection was made, the first event can be ``XRCEvent/Kind/buttonReleased``.
- Taps and double taps produce an event each time.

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
