# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## [0.4.0] — 2026-12-19

A feature release, compatible with 0.3.x: no change to the public API of XRCKit and XRCKitTesting, and a
new optional product, XRCKitUI. Update with `.upToNextMinor(from: "0.4.0")`; apps that use
`.upToNextMinor(from: "0.3.0")` or `"0.3.1"` stay on 0.3.x until they change their requirement.

Tested on the Mac and on the iOS Simulator with virtual remotes. On a real remote (firmware 2.1.2, an iPhone
with iOS 18): the dashboard's five tabs, in an app built on XRCKitUI.

### Added

- **XRCKitUI**, a new optional library product (iOS 18 or later; empty on other platforms): the example
  app's SwiftUI interface, made reusable for any app. `XRCDashboard` shows a remote in five tabs (Remote,
  Live Events, Haptics, Screen, Motion) with the event log, from an `XRCDashboardModel` that owns the
  remote's event stream and logs its state. An app can add one toolbar item to every tab and sections to
  the Remote tab, follow the events Live Events records (`onEvent`), add its own log entries
  (`addLogEntry`), reserve the remote for an operation of its own (`exclusiveOperation`: every command,
  connection change and sensor start of the dashboard is refused and its control disabled until it ends),
  say when its own screen covers the dashboard (`isCovered`), hand the remote and the log over to a new
  model (`close()`, `continuing:`), and show Auto Connect and Release in Background settings
  (`XRCDashboardSettings`, with an optional note). A remote of XRCKitTesting's simulator is recognized as
  virtual without being declared. XRCKitUI depends on XRCKit only; XRCKit doesn't depend on it, and an app
  that links only XRCKit contains none of it. See XRCKitUI's documentation.
- What XRCKitUI's dashboard adds to XRCDemo 0.3.x's interface (connection management, Live Events, the
  haptic effect library, the pattern editor, predefined patterns, screen texts and images, motion values,
  charts and turns, the log):
  - **Screen › Drawing**, a third choice beside Text and Image: a PencilKit canvas with the screen's 2:1
    ratio (finger or Apple Pencil), pen, eraser, line width, Undo, Redo, Invert, Clear Drawing (local only,
    never the remote's screen), the exact 128 × 64 preview from XRCKit's image conversion, Send Drawing and
    **Auto Send** (off by default): the drawing is sent once each stroke ends, and after Undo and Redo, never
    during a stroke, through XRCKit's screen queue (one image written, the newest one waiting, an image equal
    to the remote's last one never sent again). Turning it on, opening Drawing, loading the saved drawing,
    Clear Drawing, Invert and a reconnection send nothing; it turns off when Drawing is left, in the
    background, on a disconnection or an exclusive operation, and never turns on by itself. The drawing is
    kept in `Application Support/ScreenDrawing.json`, saved a second after the last change; an unreadable
    file is moved aside, never overwritten.
  - **Screen › Image** draws any of the 52 playing cards (Rank and Suit pickers); the Ace of Spades is
    unchanged.
  - **Haptics › Repeat**: Loop and Interval (200 ms to 10 s) for vibrations, effects, ready-made patterns and
    the pattern editor. Each repetition starts Interval after the reported end of the previous play, never
    during it; a bar on every Haptics screen shows the play count and Stop. The loop stops with Stop, another
    play, an error, a disconnection, an exclusive operation or when Haptics is left; it never restarts by
    itself. A vibration already accepted finishes on the remote.
  - Effect names read `21 · Medium Click 1 (100%)`. **Open in Editor** (formerly Edit Copy) opens a copy of a
    ready-made pattern in the pattern editor and asks before replacing your own steps. Add Pause appears
    among vibration steps only on remotes that can pause between them. A vibration's rows read Vibration,
    End pulse and Expected total; after it plays, the time is labelled as timed on the device, next to the
    expected length.
  - The Motion tab shows a 3D figure of the remote that combines the gyroscope and the accelerometer, so it
    follows turns on a table as well as tilts. Turns are relative (no compass): the gyroscope's offset is
    measured while the remote is still, and **Reset Orientation** sets the reference again. The figure is
    seen from the front with no added turn: lying flat after Reset Orientation, it points straight up the
    screen.
  - Motion shows what the sensors are doing before the figure can be trusted: Initializing… until the first
    readings arrive, Calibrating… only while the gyroscope's offset is really being measured (with Keep the
    remote still. if that lasts), then the usual values; nothing spins while disconnected or paused. When no
    reading arrives within 2 s of a sensor starting, it says No accelerometer (or gyroscope) data received.,
    and recovers by itself at the first reading. Turning the accelerometer off and on while the gyroscope
    stays on keeps the gyroscope's offset; any new connection, another remote, a gap in the gyroscope's
    readings or turning it off measures it again.
  - **Experimental:** **Rotation Lab** in the Motion tab, in every build: a dial with the angle turned since
    Reset, Still/Moving, and the turns recognized with a choice of preset (direction, quarter, half or other,
    estimated angle, duration, counts), to explore rotation measurement without writing code. It uses
    the figure's estimator and `XRCTurnDetector`; while it is shown, Motion's own work pauses and its
    switches are kept.
  - In Core Bluetooth selection mode, Choose Remote opens a list of nearby remotes, strongest first, with
    the one whose button is held marked.
  - Only the tab in use works: a hidden tab, the app in the background or a dashboard covered by the app's
    own screen records no events, runs no sensor and animates nothing. Settings, selections and results
    stay, and the tab picks up at once when shown again. Live Events' stream is open only while that tab is
    shown: events that happen elsewhere are never recorded nor replayed, and `onEvent` is called only for the
    events Live Events records. Coming back to Motion measures the gyroscope's offset again and takes the
    current heading as the reference.
  - The Motion tab does much less work while shown: its charts and values are redrawn at most 10 times per
    second, a value only when its text changes, and the figure redraws alone. Every reading is still kept
    and reaches the figure; switches, Reset Orientation, the position, Still and Calibrating… show at once.
  - Shorter texts on every tab; Live Events' Reset sits just before the app's toolbar item.

### Changed

- Documentation: `XRCHapticPlayback.startedAt` and `endedAt` say what they time (the device's reception of
  the remote's answers, Bluetooth delays included), and Using Haptics says that firmware 2.1.x adds its
  20 ms end pulse once, after the last vibration step, never after library effects. Tests lock vibration
  encoding and expected durations.

### Fixed

- Maintenance channel (`@_spi(XRCMaintenance)`, not part of the API): a motion stream started while a
  maintenance session is open no longer turns its sensor on under the session, including one asked for just
  before the session opened. Its state is `waiting` until the session ends (`end()` or release, with the
  connection still up), even when another `XRCRemote` of the process opened it, or until the next
  connection. Streams already running keep their notifications.
- Maintenance channel: opening a session waits for a vibration write already sent (at most 10 seconds) and
  refuses every command from its start, so a vibration the remote accepted is visible in
  `haptics.isPlaying`.
- `identify()` no longer sends its first pulse when a maintenance session opened while the remote's name
  was being written to its screen.

### Example app

- XRCDemo's interface moved into XRCKitUI (changes listed above): the app now shows `XRCDashboard` and
  keeps its Virtual Remote mode, its Mode section and its settings (same stored keys). Its tests of the
  interface's models moved to XRCKitUI's tests. The Virtual Remote panel can also make a quarter turn
  either way, lying face up.
- XRCDemo no longer contains its Debug-only rotation tools (Motion Recorder, Guided Calibration and the
  Debug Rotation Lab). Rotation Lab is now XRCKitUI's, in the Motion tab of every build; turn recognition
  goes through the public `XRCMotion.turns(settings:)` and `XRCTurnDetector`.

## [0.3.1] — 2026-12-18

A bug fix release, compatible with 0.3.0: no change to the API. Update with
`.upToNextMinor(from: "0.3.1")`; apps that already use `.upToNextMinor(from: "0.3.0")` receive it.

Tested on the Mac and on the iOS Simulator with virtual remotes. On a real remote (firmware 2.1.2, iPhone
XS Max with iOS 18.7), in apps that held the Bluetooth permission from an earlier Core Bluetooth version:
the picker opens, choosing a remote, closing the picker while connected or disconnected on request,
sharing the remote between apps, and removing it from the system's accessories then choosing it again.

### Fixed

- `select()` failed at once, without showing the system picker, in an app that holds the Bluetooth
  permission granted at the system prompt, for example an app that used Core Bluetooth before adopting
  AccessorySetupKit: AccessorySetupKit refuses its picker (`ASErrorDomain` code 550) while such an app has
  an active Bluetooth manager, and XRCKit created one before showing the picker. XRCKit now creates no
  Bluetooth manager before the picker, and if the app holds that permission, releases the one it uses
  while the picker is open: a connected remote is disconnected meanwhile, and connected again if the user
  closes the picker, unless the app called `disconnect()` or `pause()` meanwhile. A remote chosen while
  the app is paused is connected at `resume()`. Nothing the released manager reports later is delivered,
  and a new one is created only if the app still needs Bluetooth after the picker. Apps without that
  permission keep their connection while the picker is open, as before. See Choosing a Remote.
- `start()`, `resume()` or the automatic connection called while the picker is open now wait for it to
  close before using Bluetooth.

### Changed

- With `isLoggingEnabled`, the system's error is logged when the picker can't be shown or fails (domain,
  code and system description, never the remote's identifier). `select()` still throws
  `XRCError.selectionFailed` in these cases. Code 550 has other causes than an active Bluetooth manager,
  such as an app that isn't in the foreground: the log gives the system's reason.

## [0.3.0] — 2026-12-18

Tested on the Mac and on the iOS Simulator with virtual remotes. On a real remote (firmware 2.1.2, one
prototype, iPhone XS Max with iOS 18.7): automatic connection, the corrected motion axes, and the turn
recognition algorithm, through the example app's Debug tools and a calibration of 53 recorded gestures
replayed offline. `XRCMotion.turns(settings:)` itself is tested in simulation.

### Added

- The Apache License 2.0 (`LICENSE`, `NOTICE`).
- **Experimental:** turn recognition. `XRCMotion.turns(settings:)` reports each quarter or half turn of the
  remote around the vertical (`XRCTurn`: direction, angle, size, times, peak speed, flatness), shortly after
  the remote stops. `XRCTurnSettings` has three presets from the calibration: `.standard` (the default, turns
  from 60°), `.strict` and `.sensitive` (turns from 20°). `XRCTurnDetector` runs the same recognition on
  readings you provide. See the Detecting Turns article.
- **Experimental:** `XRCRotationTracker`, the angle turned around the vertical since a reference, with the
  gyroscope's offset measured whenever the remote is still for a second and removed.
- `XRCConfiguration.connectsAutomatically` (default true): an `XRCRemote` that remembers a remote
  connects to it as soon as it is created, as if the app called `start()`, unless the app disconnected it
  with `disconnect()`. Only the remembered remote is connected; the system picker is never shown. The
  connection starts on the next turn of the main actor, so an instance discarded at once (a SwiftUI view's
  initial value evaluated again) never uses Bluetooth.
- `pause()` and `resume()`: let go of the remote for a while without remembering it, for example while the
  app is in the background, so that the remote can go to sleep or serve another app or iPhone. `resume()`
  never overrides `disconnect()`.
- The Staying Connected article: automatic connection, disconnect, pause and forget, sharing the remote with
  other apps and devices, background use and energy.

### Changed

- **Behavior change:** creating an `XRCRemote` that remembers a remote now connects to it. Set
  `connectsAutomatically` to false to keep 0.2's behavior (nothing until `start()`). An app that called
  `start()` at launch should stop doing so: `start()` now also cancels a remembered `disconnect()`.
- `disconnect()` is remembered between launches with the selection: the remote isn't connected
  automatically until `start()` or a new selection. A lost connection, the end of the app or a Bluetooth
  outage is never taken as a disconnection. `start()`, a new selection and `forget()` clear it.
- `waitUntilConnected(timeout:)` also waits when the connection planned at creation hasn't begun yet.
- The selection record keeps its key and format: records written by 0.1 and 0.2 are read unchanged, and
  0.2 still reads the records 0.3 writes.

### Fixed

- **Motion axes (behavior change):** the remote's face is now the side with its screen. With the screen up,
  the chip reads +1 g on Z: XRCKit 0.2 reported that as face down, because its axes came from a prototype
  without a screen. The remote's axes are now the chip's: `x` and `z` of `XRCMotionSample.value`,
  `XRCOrientation.up` and rotation rates change sign compared with 0.2, face up and face down are no longer
  swapped, and neither are the left and right sides; roll is 0 with the screen up. Pitch is unchanged.
  Virtual remotes send the same readings as a real XRC.
- Core Bluetooth no longer logs an API misuse about `centralManager(_:willRestoreState:)` when state
  restoration is off: only a central created with a restore identifier implements it. Restoration, when
  turned on with `restoresConnectionInBackground`, works as before.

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
