# Using Haptics

Make the remote vibrate, from a simple buzz to patterns that carry information.

## Overview

Everything haptic goes through ``XRCRemote/haptics`` (``XRCHaptics``): play a vibration or a pattern,
follow its playback, and learn what the connected remote can do. You never deal with Bluetooth or with the
remote's haptic chip.

XRCKit's rules:

- **One playback at a time, nothing queued.** While a playback is in progress, a new one is refused with
  ``XRCError/busy`` and nothing is sent: a vibration never starts later than you asked, and nothing is
  replayed after a reconnection.
- **Checked before sending, never altered.** A pattern is checked when you create it, and its bytes again
  just before they are written. Nothing is rounded, cut or converted: an invalid pattern throws
  ``XRCError/invalidArgument(_:)`` with the reason.
- **What the remote can't do is refused, not approximated.** A pattern the connected remote can't play
  throws ``XRCError/unsupported(_:)``.
- **Durations are nominal.** They are what the remote is asked to play, not measurements of the motor.

### 1. A simple vibration

```swift
try await remote.vibrate()          // medium, 200 ms
try await remote.vibrate(.short)    // medium, 80 ms
try await remote.vibrate(.long)     // strong, 600 ms
```

``XRCRemote/vibrate(_:)`` returns once the remote has accepted the vibration.
``XRCRemote/isVibrating`` stays true until the remote reports its end.

### 2. Strength and duration

```swift
let vibration = try XRCVibration(strength: .strong, duration: .milliseconds(400))
try await remote.vibrate(vibration)
```

Three strengths: ``XRCVibration/Strength/light``, ``XRCVibration/Strength/medium`` and
``XRCVibration/Strength/strong``. There is no "off" strength. Durations go from 20 ms to 2 s, in steps of
20 ms: `XRCVibration(duration: .milliseconds(250))` throws. To round a value yourself, for example from a
slider, use ``XRCVibration/playableDuration(nearestTo:)``:

```swift
let duration = XRCVibration.playableDuration(nearestTo: .milliseconds(sliderValue))
try await remote.vibrate(XRCVibration(strength: .medium, duration: duration))
```

### 3. A predefined pattern

```swift
try await remote.haptics.play(.confirmation)
try await remote.haptics.play(.doublePulse)
```

``XRCHapticPattern/predefined`` lists them: ``XRCHapticPattern/confirmation``,
``XRCHapticPattern/notification``, ``XRCHapticPattern/success``, ``XRCHapticPattern/warning``,
``XRCHapticPattern/error``, ``XRCHapticPattern/shortPulse``, ``XRCHapticPattern/longPulse``,
``XRCHapticPattern/doublePulse``, ``XRCHapticPattern/triplePulse``, ``XRCHapticPattern/discreetTap``,
``XRCHapticPattern/softClick``, ``XRCHapticPattern/secretSignal``, ``XRCHapticPattern/countdown``,
``XRCHapticPattern/heartbeat`` and ``XRCHapticPattern/softHeartbeat``.

Each one has two versions: effects of the remote's haptic chip, and plain vibration steps. A remote plays
the first version it can (``XRCHapticPattern/versions``, ``XRCHaptics/version(of:)``). Check before
offering one:

```swift
let playable = XRCHapticPattern.predefined.filter { remote.haptics.supports($0) }
```

### 4. A custom pattern

Vibration steps work on any remote with vibration:

```swift
// Long, short: a "two" in a code the performer feels.
let two = try XRCHapticPattern([
    .vibrate(.strong, for: .milliseconds(400)),
    .vibrate(.light, for: .milliseconds(100)),
    .vibrate(.strong, for: .milliseconds(100)),
], name: "Two")
try await remote.haptics.play(two)
```

A pattern takes at most 50 slots, one per started 1.28 s of each step (``XRCHapticStep/slotCount``). A
pause, ``XRCHapticStep/pause(_:)``, is a real silence: only a remote with
``XRCFeature/vibrationPauses`` plays it. Firmware 2.1.x has none, because its lowest level still vibrates;
there a pattern with a pause throws ``XRCError/unsupported(_:)`` rather than being played with a weak
vibration in place of the silence. Separate steps by changes of strength instead, or use the chip's
effects: their waits are played by the haptic chip's own sequencer, which drives nothing during a wait,
so they are silent on every firmware, 2.1.x included:

```swift
let knock = try XRCHapticPattern(effects: [
    .effect(.strongClick), .wait(.milliseconds(150)),
    .effect(.strongClick), .wait(.milliseconds(400)),
    .effect(.softBump),
], name: "Knock")
```

An effect pattern holds at most 8 steps, waits included; a wait lasts 10 ms to 1.27 s, in steps of 10 ms.
``XRCHapticEffect/all`` lists the effects of the chip's library (``XRCFeature/hapticEffects``); they are
specific to the current hardware. Effect 118 of that library plays until stopped, which no firmware can
do, so XRCKit doesn't offer it: `XRCHapticEffect(number: 118)` throws.

A pattern can carry both versions, like the predefined ones; ``XRCHapticPattern/duration`` is nominal for
vibration steps, and a minimum (``XRCHapticDuration/atLeast(_:)``) for effects whose length isn't
documented.

### 5. Follow the playback

```swift
let playback = try await remote.haptics.play(.countdown)
print(playback.expectedDuration)        // for example "at least 1200 ms"
if let finished = try await remote.haptics.waitUntilFinished(), let end = finished.end {
    print(end)                           // how it ended
}
```

``XRCHaptics/current`` is the playback in progress and ``XRCHaptics/lastPlayback`` the latest that
ended; both are observable. ``XRCHapticPlayback/end`` says how XRCKit knows it ended:

- ``XRCHapticPlayback/End/reported``: the remote said so.
- ``XRCHapticPlayback/End/estimated``: the remote doesn't report ends; XRCKit assumed it after the
  expected duration.
- ``XRCHapticPlayback/End/notReported``: no report came before the time limit
  (``XRCHapticPlayback/deadline``). XRCKit stops waiting so that your app isn't blocked, but that limit is on
  the iPhone's side: it never proves that the motor stopped.
- ``XRCHapticPlayback/End/connectionEnded``: the connection ended first.

On firmware 2.1.x the remote adds a weak 20 ms pulse once, after the last vibration step
(``XRCHapticCapabilities/finalPulse``), never after library effects: ``XRCHaptics/expectedDuration(of:)``
counts it.

``XRCHapticPlayback/startedAt`` is when the remote's answer to the play command reached the device, and
``XRCHapticPlayback/endedAt`` when its end report did. Their difference is a timing taken on the device: it
includes Bluetooth delays and can differ from the expected duration by a few tens of milliseconds, in either
direction. It isn't a measurement of the motor.

### 6. Errors

```swift
do throws(XRCError) {
    try await remote.haptics.play(pattern)
} catch .busy {
    // Another playback is in progress. Nothing was sent.
} catch .unsupported(let feature) {
    // This remote can't play this pattern, for example `.vibrationPauses` on firmware 2.1.x.
} catch .cancelled {
    // The calling task was cancelled before the remote accepted the pattern.
} catch {
    show(error)  // notConnected, communicationFailed…
}
```

A remote using protocol 2.2 may itself refuse a command while it vibrates, with ``XRCError/busy``.

### 7. What the remote can do

```swift
let capabilities = remote.haptics.capabilities
capabilities.vibrations          // vibrations and vibration patterns
capabilities.effects             // the chip's library effects, with silent waits
capabilities.silentPauses        // silent pauses between vibration steps
capabilities.reportsPlaybackEnd  // ends reported, or estimated
capabilities.finalPulse          // the weak pulse after vibration steps, if any
```

They come from ``XRCRemote/device``, read at each connection, and stay available while the remote is
away. Before the first connection they are ``XRCHapticCapabilities/none``.

### 8. Interruptions and disconnections

- **Cancelling the calling task** before the remote accepted the pattern sends nothing more and throws
  ``XRCError/cancelled``. Once the remote accepted it, nothing can stop it: no firmware so far can stop a
  vibration. Cancelling ``XRCHaptics/waitUntilFinished()`` only stops waiting.
- **A disconnection** ends the playback on XRCKit's side (``XRCHapticPlayback/End/connectionEnded``). The
  remote may finish it on its own. After the reconnection, nothing is replayed.
- **``XRCRemote/identify()``** is a playback too: refused while another plays, and it makes haptics busy
  while its three pulses play.
- **Screen texts** wait for the end of a playback requested through XRCKit, because firmware 2.1.x
  handles no command while it vibrates (see <doc:UsingTheScreen>).
- **Inputs during a vibration**: on firmware 2.1.x the remote doesn't read its button during a vibration,
  and reports a press after it; taps are ignored. Motion readings may pause. Keep vibrations short when
  inputs matter (see <doc:FirmwareCompatibility>).

## Topics

### Playing

- ``XRCHaptics``
- ``XRCHapticPattern``
- ``XRCVibration``
- ``XRCHapticStep``
- ``XRCHapticEffectStep``
- ``XRCHapticEffect``

### Playback and capabilities

- ``XRCHapticPlayback``
- ``XRCHapticDuration``
- ``XRCHapticCapabilities``
