# Events and Timing

Know what event streams guarantee, and what they can't.

## Independent streams

Each call to ``XRCRemote/events(maximumAge:)`` creates a new stream. Every stream receives every event,
in order, from the moment it is created; a stream doesn't receive events from before its creation.
Cancelling the task that consumes a stream ends that stream only.

A stream keeps at most the 32 most recent events it hasn't delivered yet.

## No duplicates, no replay

- The remote numbers its button changes. A notification received twice is delivered once.
- An event is delivered only when the button state changes.
- When XRCKit connects or reconnects, it reads the button's current state into
  ``XRCRemote/isButtonPressed`` without emitting an event. Presses made while the remote was disconnected
  are never delivered.
- If the button was already held when the connection was made, the first event can be
  ``XRCEvent/Kind/buttonReleased``.

## Late events

An event that reaches your code late is often worse than no event. By default, a stream drops an event
that waited more than one second between its arrival in XRCKit and its reading by your code.
Pass another duration, or `nil` to keep every event:

```swift
for await event in remote.events(maximumAge: .milliseconds(300)) { … }
```

What this measures, precisely:

- The age starts when Core Bluetooth delivers the notification to XRCKit, on the main thread, and ends
  when your code reads the event. It uses a monotonic clock.
- It doesn't include the time before that: the Bluetooth connection interval, the system's delivery, or
  a busy main thread. The remote doesn't timestamp its events, so XRCKit can't know when the button
  physically moved.
- In particular, if the system holds Bluetooth notifications while your app is suspended and delivers
  them when it resumes, those events arrive with an age close to zero and aren't dropped. If a late
  press would be harmful in your app, also check that your app is active, or compare
  ``XRCRemote/isButtonPressed`` with what you expect.
- The button state (``XRCRemote/isButtonPressed``) is always updated, even when the event is dropped.
