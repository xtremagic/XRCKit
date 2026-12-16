# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## [0.2.0] — 2026-12-16

A pre-release for early integration, before 1.0. Tested on the Mac and on iOS 26.5 and 27.2 Simulators,
with virtual remotes. On a real remote (firmware 2.1.2, one prototype), only selection, connection,
reconnection, button, magnet, taps as the firmware reports them, vibrations, `identify()` and background
use were checked. The double-tap handling added since, haptic patterns, screen texts and images, motion and
the 2.2 protocol are tested in simulation only.

### Changed

- XRCKit works with firmware 2.1.x (2.1.2 is the verified reference) as well as the 2.2 protocol, which
  was revised: Capabilities, Device Information, Input State and numbered Input Events. The protocol is
  detected at each connection.
- `XRCEvent` is a struct: `kind` (`XRCEvent.Kind`), `receivedAt`, `occurredAt` (`XRCEventTime?`) and
  `sequence` (`XRCEventSequence?`). Filter with `event.kind == .buttonPressed`.
- `isButtonPressed` is `Bool?`: `nil` while the state isn't known.
- `maximumAge` counts from the physical time when the remote provides one.
- `vibrate(_:)` plays through `remote.haptics`: it throws `XRCError.busy` while another playback is in
  progress, and `isVibrating` lasts until the remote reports the end (or XRCKit's time limit).
- `XRCVibration(strength:duration:)` no longer rounds: a duration that isn't a multiple of 20 ms throws;
  `XRCVibration.playableDuration(nearestTo:)` rounds explicitly.
- `identify()` is composed by XRCKit: the remote's name on its screen and three pulses; it is a haptic
  playback, refused while another plays.
- Screen texts wait for the end of a haptic playback as the remote reports it, not for a fixed duration.
- The haptics documentation tells which pauses are silent on firmware 2.1.x: waits between library effects
  are; pauses between vibration steps need `XRCFeature.vibrationPauses`.
- The first image an `XRCRemote` sends to a remote starts with an empty write, which empties the remote's
  image buffer: a transfer cut in the middle by an earlier session of the app can no longer shift the
  next image. If that write gets no answer, later images to that remote are sent without it.
- XRCKit's timers (tap window, connection timeouts, reconnection delays, screen spacing, `identify()`)
  run on the engine's clock, so virtual remotes control them.
- An `XRCRemote` released by its owner stops its timers, ends its nearby-remotes stream and ends the
  playback in progress (`.connectionEnded`): a task waiting in `haptics.waitUntilFinished()` returns, and
  no task stays asleep on the clock. Virtual remotes stop their motion and playback timers when released.

### Added

- `device` (`XRCDeviceInfo`): firmware version, `XRCFirmwareSupport`, `XRCCapabilities` (`XRCFeature`),
  `isUpdateRecommended`.
- Magnet, tap and double-tap events; `isMagnetDetected`.
- `lastDisconnection` (`XRCDisconnection`).
- `XRCConfiguration.selectionKey`, for several remotes at once.
- `XRCError.unsupported(_:)` and `XRCError.incompatibleFirmware`.
- `XRCFeature`, `XRCEvent.Kind` and `XRCVibration.Strength` conform to `CaseIterable`.
- Haptics, under `remote.haptics` (`XRCHaptics`): `play(_:)`, `waitUntilFinished()`, `current`,
  `lastPlayback`, `isPlaying`, `capabilities` (`XRCHapticCapabilities`), `supports(_:)`, `version(of:)`,
  `expectedDuration(of:)`. `XRCHapticPattern` of vibration steps (`XRCHapticStep`: vibrations and, where
  the remote announces them, silent pauses; 50 slots) or of library effects (`XRCHapticEffectStep`,
  `XRCHapticEffect`: the 122 effects of the chip's library without effect 118, and waits; 8 steps), or
  both; 15 predefined patterns (`XRCHapticPattern.predefined`). `XRCHapticPlayback` tells how a playback
  ended: reported, estimated, not reported before XRCKit's time limit, or connection ended.
  `XRCHapticDuration` distinguishes nominal durations from lower bounds. One playback at a time, nothing
  queued, nothing replayed after a reconnection.
- `XRCFeature.vibrationPauses` (protocol 2.2, Capabilities bit 13).
- `XRCTapMode` and `events(maximumAge:taps:)`: by default (`.exclusive`) a double tap is delivered alone,
  and a tap once it can't be the start of a double tap (350 ms, provisional); `.immediate` delivers taps as
  the remote reports them. Remotes that report exclusive gestures (protocol 2.2, Capabilities bit 12) are
  not delayed.
- Screen text: `XRCScreenText` (printable ASCII, line breaks and card suits, checked and never altered;
  49 bytes), `XRCCardSuit`, `showText(_:)`, `clearScreen()` and `lastScreenText`. Texts are written at least
  200 ms apart and not during a vibration requested through XRCKit; a waiting text replaced by a newer one
  throws `XRCError.superseded`.
- `XRCError.superseded`.
- The screen, under `remote.screen` (`XRCScreen`): `show(_:)` for texts and images, `clear()`,
  `lastContent` (`XRCScreenContent`), `pending`, `transfer` (`XRCScreenImageTransfer`: acknowledged bytes,
  progress, packet length), `supportsText`, `supportsImages`. `showText(_:)`, `clearScreen()` and
  `lastScreenText` are unchanged; `lastScreenText` is `nil` once an image is shown.
- Screen images: `XRCScreenImage` (128 × 64 pixels, the screen's 1024-byte bitmap, pixel access,
  `inverted()`, `makeCGImage(lit:unlit:)` for previews) and `XRCScreenImageSource`, which converts a
  `CGImage`, image data, a `UIImage` (iOS) or an `NSImage` (macOS): placement (`Layout`: fit, fill,
  stretch or pixel for pixel, quarter-turn rotation, transparency as black, white or shape), conversion
  (`Conversion`: threshold, Floyd–Steinberg or Atkinson dithering, inversion, thin lines kept; presets
  `.drawing`, `.photo`, `.lineArt`), asynchronous variants that run away from the calling actor, and
  limits on the picture's size. An image is sent in acknowledged writes as long as one Bluetooth packet;
  a request made meanwhile waits for the transfer to end; a transfer cancelled midway is never drawn, the
  next image discards its bytes, and nothing is replayed after a reconnection.
- `XRCScreenText(converting:)`: an explicit conversion of user text to what the screen can show (accents
  removed, typographic quotes, dashes and ellipses replaced, outlined suits turned into suits), checked
  after conversion. The strict initializers are unchanged and never alter a text.
- Motion, under `remote.motion` (`XRCMotion`): accelerometer readings in g and gyroscope readings in
  degrees per second, in the remote's axes (`XRCMotionSample`, `XRCMotionVector`), through
  `accelerations()` and `rotationRates()`; the orientation computed from gravity (`XRCOrientation`: face
  up, face down, upright, upside down, left or right side up, undetermined; pitch, roll, stillness),
  through `orientationChanges()`, with hysteresis and a minimum duration set by `XRCOrientationSettings`
  (provisional defaults); `XRCSensorState` and the rate actually received. A sensor is subscribed only
  while a stream needs it, with one Bluetooth subscription shared by all streams.
- `Examples/XRCDemo`, an iOS example app that uses XRCKit's public API only, with a Physical Remote and
  a Virtual Remote mode.
- **XRCKitTesting**, a second product that depends on XRCKit: `XRCSimulator` (virtual Bluetooth
  environment, Bluetooth availability, simulated system picker, manual or real-time timing,
  `settle()`, `advance(by:)`, `run(_:)`), `XRCVirtualRemote` (button, magnet, taps, double taps, motion,
  range, power, restart, faults; its screen, playbacks and refusals), `XRCVirtualFirmware` (2.1.2, other
  2.1.x builds, the first 2.1 build, experimental 2.2, unrecognized), `XRCVirtualClock`, `XRCVirtualScreen`, `XRCVirtualHapticPlayback`,
  `XRCVirtualRefusal` and `XRCMotionScenario`. A DocC catalog with a quick start and fifteen examples.
- A maintenance channel for the official XRC app (`@_spi(XRCMaintenance)`, not part of the API). Its
  Haptic Sequence writes are checked like the public API's, and it plays only a sequence it wrote. One
  session at a time per remote, across every `XRCRemote` of the process; it reports the connection's
  packet length, sends nothing from a cancelled task, and documents what stays available, what is refused
  and what stops while it is open.
- `XRCSimulator.clearHistory()` and `XRCVirtualRemote.clearHistory()`: forget what virtual remotes recorded
  (playbacks that ended, refusals, screen history, commands received) without changing their state, for
  simulations that run for hours.

### Removed

- `firmwareVersion` (use `device?.firmwareVersion`), `isFirmwareUpdateRequired` and
  `XRCError.firmwareUpdateRequired`.
- The extension point for add-on packages (`@_spi(XRCExtensions)`).

## 0.1.0 (development, never tagged)

### Added

- `XRCRemote`: selection, connection, automatic reconnection to the selected remote only, voluntary
  disconnection, forgetting the selection, `waitUntilConnected(timeout:)`.
- Selection modes: `automatic` (from the app's Info.plist), `accessorySetupKit` (system picker),
  `coreBluetooth` (`nearbyRemotes()` and `select(_:)`, with a "button held" marker to point at a remote).
- Button events (`buttonPressed`, `buttonReleased`) through independent `AsyncStream`s, with stale-event
  filtering (`maximumAge`) and duplicate suppression by sequence number.
- `vibrate(_:)` with `XRCVibration` (light, medium, strong; 20 ms to 2 s) and `identify()`.
- `firmwareVersion` (Device Information service) and `isFirmwareUpdateRequired`.
- `XRCAvailability`, `XRCConnectionState`, `XRCEvent`, `XRCError` (typed throws).
- An extension point for add-on packages (SPI, not part of the public API).
