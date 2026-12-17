# XRCDemo

XRCDemo is the example app of XRCKit. It shows how an app chooses an XRC remote, connects to it, follows its
button, magnet and taps, plays haptics (vibrations, predefined and custom patterns, library effects), sends
`identify()`, screen texts and images, and follows the remote's motion. It uses XRCKit's public API only, from this repository's package,
and XRCKitTesting for its Virtual Remote mode.

## Open and run

1. Open `Examples/XRCDemo/XRCDemo.xcodeproj` in Xcode 26 or later. Xcode resolves XRCKit from the
   repository's root (`../..`); there is no other dependency. The app's own version, in its project, is
   unrelated to XRCKit's.
2. In the Simulator, choose the **XRCDemo** scheme and run. The Simulator has no Bluetooth: in the Remote
   tab, choose **Virtual** to use a virtual remote (see below). In Physical mode, choosing a remote reports
   that Bluetooth is unavailable.
3. On an iPhone or iPad (iOS 18 or later), create `Config/Signing.local.xcconfig` (Git ignores it):

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   XRCDEMO_BUNDLE_IDENTIFIER = com.yourcompany.XRCDemo
   ```

   Then run on the device. Close any other app connected to the remote first: a connected XRC stops
   advertising.

Tests (Swift Testing, the app's own model): **Product > Test**, or

```sh
xcodebuild test -project Examples/XRCDemo/XRCDemo.xcodeproj -scheme XRCDemo \
  -destination 'platform=iOS Simulator,name=iPhone 17e' -parallel-testing-enabled NO
```

## Physical and virtual remotes

The Remote tab's **Mode** switches between a **Physical** remote, over Bluetooth, and a **Virtual** one,
simulated by XRCKitTesting. The mode is remembered. Switching disconnects the current remote and starts
again from a new `XRCRemote`; in virtual mode no Bluetooth object is created, so no permission is asked.

In virtual mode every tab shows a purple **Virtual** button: it opens the Virtual Remote panel (a sheet on
iPhone, a side panel on iPad), and reminds you which mode is active. The panel shows the remote, its
128 × 64 screen and its vibrations, and acts on it:

- the button (press and hold the drawn button, or Hold Button), the magnet, Tap, Double Tap, 3 Taps;
- the orientation: six positions, pitch and roll, Shake;
- Bluetooth (On, Off, Not Allowed), In Range, Turned On, Restart Remote.

The virtual remote behaves as firmware 2.1.2: a double tap is reported as a tap then a double tap, input
states are unknown until they change, nothing is reported while the motor runs. Its screen shows images
pixel for pixel; texts are an approximation, marked with ≈. A vibration is shown as its steps and length,
not as what it feels like. Everything else in the app (the tabs, the log) is XRCKit's real behavior. A
virtual remote proves nothing about a real one.

## What it shows

| Tab | Content | XRCKit API |
| --- | --- | --- |
| Remote | Bluetooth state, connection status, Choose Remote…, Connect, Disconnect, Forget, Auto Connect, Release in Background, firmware version and support, capabilities, Identify Remote | `availability`, `select()`, `start()`, `disconnect()`, `pause()`, `resume()`, `forget()`, `connectsAutomatically`, `connectionState`, `selection`, `device`, `lastDisconnection`, `identify()`, `isVibrating` |
| Live Events | The button (pressed, released or unknown), the magnet, taps and double taps, a counter per event; the tap mode (Exclusive or Immediate) | `isButtonPressed`, `isMagnetDetected`, `events(maximumAge:taps:)`, `XRCTapMode` |
| Haptics | In the order a newcomer discovers them: the playback in progress and how the last one ended; a vibration (strength, duration, and the playback's total with the firmware's end pulse); the effect library by family, searchable, where tapping an effect plays it and Add appends it to the pattern; a pattern editor (vibrations or effects, an empty state, examples, a numbered timeline with the step estimated to be playing, numbered steps edited in a sheet, add, duplicate, delete, reorder, room used, XRCKit's reasons for a refusal); the 15 predefined patterns with their timeline and length, marked when the remote can't play them, which can be copied to the editor; the remote's haptic capabilities, explained, in a collapsed Technical Details section | `haptics`, `play(_:)`, `current`, `lastPlayback`, `capabilities`, `supports(_:)`, `version(of:)`, `expectedDuration(of:)`, `XRCHapticPattern`, `XRCHapticStep`, `XRCHapticEffectStep`, `XRCHapticEffect`, `XRCVibration` |
| Screen | **Text**: a text with card suits and line breaks, its size, an approximate preview, Convert to ASCII, Show on Remote, Clear Screen, Live Updates. **Image**: a built-in example or a photo, the original, the exact monochrome preview, scaling, threshold, dithering, invert, reset, Send Image, Clear Screen, the transfer's progress. For both: what was requested, what the remote accepted, and that the actual screen isn't reported | `screen`, `show(_:)`, `clear()`, `lastContent`, `pending`, `transfer`, `supportsImages`, `XRCScreenText`, `XRCScreenText(converting:)`, `XRCCardSuit`, `XRCScreenImage`, `XRCScreenImageSource`, `XRCError.superseded` |
| Motion | Accelerometer and gyroscope switches with their state and rate, the tilt drawn in 3D (no heading), position and Still/Moving, pitch and roll, the speed of a turn flat on the table (yaw rate), turns recognized with a choice of preset (experimental), X/Y/Z charts of the last 6 s, the axes | `motion`, `accelerations()`, `rotationRates()`, `orientationChanges()`, `turns(settings:)`, `XRCTurn`, `XRCTurnSettings`, `XRCOrientation`, `XRCSensorState`, `accelerometerRate`, `gyroscopeRate` |
| Log (button at the top left of every tab) | Events, commands, haptic playbacks and how they ended, state changes, newest first; copy, share, clear; the last 500 entries | `XRCEvent.receivedAt`, `occurredAt`, `sequence`, `XRCHapticPlayback.end` |

- **Selection** uses AccessorySetupKit (`NSAccessorySetupKitSupports` and `NSAccessorySetupBluetoothServices`
  in `Config/Info.plist`): the system shows its accessory picker and the app needs no Bluetooth permission.
  See XRCKit's *Choosing a remote*.
- **Only the remote you chose.** XRCDemo uses Bluetooth only once you choose a remote. At each launch it
  connects automatically to the remote chosen earlier, and reconnects after each loss, unless you tapped
  Disconnect: that is remembered until you tap Connect (`XRCConfiguration.connectsAutomatically`,
  `disconnect()`, `start()`). It never shows the picker by itself and never connects to another remote.
  The Remote tab shows Connected, Connecting, Waiting for your XRC, Bluetooth Off, Disconnected or No
  Remote Selected. Commands are sent only when you tap their button.
- **Released in the background.** While XRCDemo is in the background it lets go of the remote (`pause()`),
  so the remote can sleep or serve another iPhone, and reconnects when it comes back (`resume()`). The
  Remote tab's Connection Settings turn this and Auto Connect off; they don't apply to the virtual remote.
- **Unknown stays unknown.** When the firmware hasn't reported a state (`nil`), the app says *Unknown*: for
  example the button held or the magnet present when the remote started, with firmware 2.1.x.
- **Times are reception times.** The log shows when the iPhone received each event. A physical time is
  shown, marked *physical*, only when the remote provides one (`occurredAt`); firmware 2.1.x doesn't. An
  event that reached the app 100 ms or more after its reception says so.
- **Tap modes.** The Live Events tab switches the event stream between `XRCTapMode.exclusive` (the
  default: one event per gesture, a tap delivered about 350 ms after its reception) and `.immediate` (taps
  as the remote reports them). The change is logged, and each tap or double tap in the log says how long
  after its reception it was delivered, to compare the modes.
- **Requested is not shown.** The Screen tab separates what XRCDemo asked for, what the remote accepted
  (`screen.lastContent`), and the actual screen, which the remote never reports. A text that XRCKit
  can't draw is refused with XRCKit's explanation, never altered. With Live Updates, texts typed faster
  than XRCKit sends them are logged as superseded. The text field doesn't replace quotes and dashes with
  typographic ones; Convert to ASCII, off by default, removes accents explicitly.
- **Images sent on request only.** The Image part shows exactly the 128 × 64 pixels that would be sent,
  enlarged without smoothing; changing a setting only updates the preview. The examples (playing card,
  suits, digit, ESP symbols, shapes, an original logo, an SF Symbol, a QR code, test patterns) are drawn by
  the app at run time; none is shipped as a file. A photo chosen with the system picker (no permission
  needed) stays in memory: it is never saved or sent anywhere but to the remote. The QR code decodes in
  the app's tests from the pixels sent; whether a camera reads it on the real screen isn't verified.
- **Haptics as they are.** One playback at a time: a command during another is refused (`busy`) and shown,
  never queued. A pattern the remote can't play, such as vibration steps with a pause on firmware 2.1.x, is
  marked and refused, never approximated. Timelines draw nominal lengths and drive amplitudes on one time
  scale; effects whose length isn't documented are dashed, and lengths are never presented as measured.
  Firmware 2.1.x ends every vibration with a weak 20 ms step of its own: the app shows the vibration's
  length and the playback's, 20 ms longer, as XRCKit counts it. While a custom pattern plays, the step
  highlighted is estimated from nominal lengths: no firmware reports its progress.
  The log says how each playback ended: reported by the remote, estimated, not reported in time, or
  connection ended.
- **Motion on demand.** A sensor is on only while its switch is on: XRCKit subscribes when the first stream
  starts and unsubscribes after the last. Positions and Still/Moving changes go to the log; readings don't.
  The orientation is a tilt relative to gravity; face up means the screen toward the ceiling. A turn flat
  on the table (yaw) is detected by the gyroscope, whose speed is shown; the remote has no compass, so the
  drawing never shows a heading. Recognize Turns lists the last quarter and half turns XRCKit reported
  (experimental), with the Sensitive, Standard or Strict preset.
- **Rotation Lab (Debug builds only, experimental).** From the Motion tab: a dial that follows the
  remote's orientation around the vertical continuously, relative to a reference set by Reset Orientation
  (the gyroscope integrated, its offset learned at rest; an estimate that drifts, never a heading), and,
  separately, clockwise and counterclockwise turns around the vertical recognized from the gyroscope (speed projected on the up
  direction from the accelerometer), with their start, end, angle and size (quarter or half turn), one
  event per gesture, shown on an animated dial. Its Motion Recorder records labelled gestures (raw readings,
  reception times), charts and compares them, replays them through the detector's settings and exports
  them as CSV. **Guided Calibration** runs a campaign of guided measurements (a dial with the target, sounds,
  an automatic zero) and saves each one for offline analysis: XRCKit's turn presets come from it. These
  tools use an instrumented twin of XRCKit's `XRCTurnDetector` (a test checks they agree) and are compiled
  in Debug builds only.
- **No background mode.** While XRCDemo is suspended (in the background, iPhone locked), it receives nothing.
  If the system holds the remote's notifications and delivers them when the app resumes, their reception
  time is the time of that delivery, not of the press. See XRCKit's *Events and timing*.

## Layout

| Path | Content |
| --- | --- |
| `XRCDemo/XRCDemoApp.swift` | Entry point |
| `XRCDemo/Model/DemoSession.swift` | The mode (physical or virtual), remembered, and the model of that mode |
| `XRCDemo/Model/DemoModel.swift` | The `XRCRemote`, the event stream, the commands and what the log records |
| `XRCDemo/Model/EventLog.swift` | Bounded log and its text export |
| `XRCDemo/Model/Presentation.swift` | Titles, symbols and colours for XRCKit's values |
| `XRCDemo/Views/` | One file per tab, plus shared components |
| `Config/` | `XRCDemo.xcconfig` (shared settings), `Info.plist` (AccessorySetupKit keys) |
| `XRCDemo/Model/MotionMonitor.swift` | The Motion tab: switches, streams, chart history |
| `XRCDemo/Views/VirtualRemotePanel.swift` | The Virtual Remote panel and the virtual remote's drawing |
| `XRCDemo/Model/HapticEditor.swift` | The pattern editor's steps and timelines |
| `XRCDemo/Model/ScreenImageEditor.swift`, `ScreenImageExamples.swift` | The Image part: picture, settings, preparation away from the main actor, built-in examples |
| `XRCDemo/Model/Calibration*.swift`, `RotationLab.swift`, `RotationGestureDetector.swift`, `RelativeOrientationTracker.swift`, `MotionRecording.swift` | Debug only: Rotation Lab, the Motion Recorder and Guided Calibration |
| `XRCDemoTests/` | Tests of the event log, the tap mode setting, the screen text and image editors, the pattern editor, the motion switches, automatic connection, and the Debug rotation tools |
