# XRCDemo

XRCDemo is the example app of XRCKit. It shows how an app chooses an XRC remote, connects to it, follows its
button, magnet and taps, plays haptics (vibrations, predefined and custom patterns, library effects, the
pattern editor, Loop and Interval), sends `identify()`, screen texts and images (including the 52 playing
cards) and a PencilKit drawing (Send Drawing, Auto Send), and follows the remote's motion (a 3D orientation
figure, turns and Rotation Lab, both experimental). It uses XRCKit's public API only, from this repository's package,
and XRCKitTesting for its Virtual Remote mode.

Its interface is XRCKitUI's `XRCDashboard`: the five tabs and the log described below live in the package
(`Sources/XRCKitUI`), so that any app can show them. The app itself is small: `DemoSession` creates the
remote and the dashboard's model for the chosen mode, and `RootView` shows the dashboard with the app's
Mode section in the Remote tab and, in virtual mode, the Virtual Remote button and panel.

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

Tests (Swift Testing, the app's own model: modes and settings): **Product > Test**, or

```sh
xcodebuild test -project Examples/XRCDemo/XRCDemo.xcodeproj -scheme XRCDemo \
  -destination 'platform=iOS Simulator,name=iPhone 17e' -parallel-testing-enabled NO
```

The interface's own tests (log, editors, motion, automatic connection) are XRCKitUI's: run them with the
package's `XRCKit-Package` scheme (see the repository's README).

## Physical and virtual remotes

The Remote tab's **Mode** switches between a **Physical** remote, over Bluetooth, and a **Virtual** one,
simulated by XRCKitTesting. The mode is remembered. Switching disconnects the current remote and starts
again from a new `XRCRemote`; in virtual mode no Bluetooth object is created, so no permission is asked.

In virtual mode every tab shows a purple **Virtual** button: it opens the Virtual Remote panel (a sheet on
iPhone, a side panel on iPad), and reminds you which mode is active. The panel shows the remote, its
128 × 64 screen and its vibrations, and acts on it:

- the button (press and hold the drawn button, or Hold Button), the magnet, Tap, Double Tap, 3 Taps;
- the orientation: six positions, pitch and roll, Shake, and a quarter turn either way lying face up (for
  Rotation Lab);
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
| Haptics | In the order a newcomer discovers them: the playback in progress and how the last one ended; a vibration (strength, duration, and the playback's total with the firmware's end pulse); the effect library by family, searchable, where tapping an effect plays it and Add appends it to the pattern; a pattern editor (vibrations or effects, an empty state, examples, a numbered timeline with the step estimated to be playing, numbered steps edited in a sheet, add, duplicate, delete, reorder, room used, XRCKit's reasons for a refusal); the 15 predefined patterns with their timeline and length, marked when the remote can't play them, which can be opened in the editor; the remote's haptic capabilities, explained, in a collapsed Technical Details section; **Repeat**: Loop and Interval, with the play count and Stop on every Haptics screen | `haptics`, `play(_:)`, `current`, `lastPlayback`, `capabilities`, `supports(_:)`, `version(of:)`, `expectedDuration(of:)`, `XRCHapticPattern`, `XRCHapticStep`, `XRCHapticEffectStep`, `XRCHapticEffect`, `XRCVibration` |
| Screen | **Text**: a text with card suits and line breaks, its size, an approximate preview, Convert to ASCII, Show on Remote, Clear Screen, Live Updates. **Image**: a built-in example (including any of the 52 playing cards) or a photo, the original, the exact monochrome preview, scaling, threshold, dithering, invert, reset, Send Image, Clear Screen, the transfer's progress. **Drawing**: a PencilKit canvas (pen, eraser, width, Undo, Redo, Invert, Clear Drawing), the exact preview, Send Drawing, Auto Send after each stroke. For all three: what was requested, what the remote accepted, and that the actual screen isn't reported | `screen`, `show(_:)`, `clear()`, `lastContent`, `pending`, `transfer`, `supportsImages`, `XRCScreenText`, `XRCScreenText(converting:)`, `XRCCardSuit`, `XRCScreenImage`, `XRCScreenImageSource`, `XRCError.superseded` |
| Motion | Accelerometer and gyroscope switches with their state and rate, a 3D figure that follows tilts and turns (relative heading, Reset Orientation), position and Still/Moving, pitch and roll, the speed of a turn flat on the table (yaw rate), turns recognized with a choice of preset (experimental), X/Y/Z charts of the last 6 s, the axes; **Rotation Lab** (experimental): a dial with the angle turned since Reset, Still/Moving, the turns recognized (experimental; quarter, half or other; direction, estimated angle, duration) with their counts, and a Sensitivity choice (Standard, Strict or Sensitive preset) | `motion`, `accelerations()`, `rotationRates()`, `orientationChanges()`, `turns(settings:)`, `XRCTurn`, `XRCTurnSettings`, `XRCOrientation`, `XRCSensorState`, `accelerometerRate`, `gyroscopeRate` |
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
- **Only the tab shown works.** Each tab tests one feature: a hidden tab records no events, runs no
  sensor and animates nothing, and picks up as soon as it is shown again, with its settings and results.
  Events that happen while Live Events is hidden aren't recorded or replayed. The connection stays up.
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
  enlarged without smoothing; changing a setting only updates the preview. The examples (any of the 52
  playing cards, suits, digit, ESP symbols, shapes, an original logo, an SF Symbol, a QR code, test
  patterns) are drawn by the app at run time; none is shipped as a file. A photo chosen with the system picker (no permission
  needed) stays in memory: it is never saved or sent anywhere but to the remote. The QR code decodes in
  the app's tests from the pixels sent; whether a camera reads it on the real screen isn't verified.
- **Drawings sent when you ask.** The Drawing part shows the exact 128 × 64 preview of the canvas. Send
  Drawing sends it once; with Auto Send (off by default) it is sent when a stroke ends and after Undo and
  Redo, never during a stroke, through XRCKit's screen queue. Loading the drawing, Clear Drawing, Invert and
  a reconnection send nothing, and Clear Drawing never clears the remote's screen. Auto Send turns off when
  you leave Drawing, in the background or on a disconnection. The drawing stays on the device, in the app's
  `Application Support/ScreenDrawing.json`.
- **Haptics as they are.** One playback at a time: a command during another is refused (`busy`) and shown,
  never queued. A pattern the remote can't play, such as vibration steps with a pause on firmware 2.1.x, is
  marked and refused, never approximated. Timelines draw nominal lengths and drive amplitudes on one time
  scale; effects whose length isn't documented are dashed, and lengths are never presented as measured.
  Firmware 2.1.x ends every vibration with a weak 20 ms step of its own: the app shows the vibration's
  length and the playback's, 20 ms longer, as XRCKit counts it. While a custom pattern plays, the step
  highlighted is estimated from nominal lengths: no firmware reports its progress.
  The log says how each playback ended: reported by the remote, estimated, not reported in time, or
  connection ended. With Loop, each repetition starts Interval after the reported end of the previous
  play, never during it; Stop, another play, an error, a disconnection or leaving Haptics ends the loop,
  and nothing restarts it by itself.
- **Motion on demand.** A sensor is on only while its switch is on: XRCKit subscribes when the first stream
  starts and unsubscribes after the last. Positions and Still/Moving changes go to the log; readings don't.
  The orientation is a tilt relative to gravity; face up means the screen toward the ceiling. A turn flat
  on the table (yaw) is detected by the gyroscope, whose speed is shown. The 3D figure combines both
  sensors: its tilt comes from gravity, its heading is relative to where it was when the sensors started or
  to Reset Orientation, never a compass heading (the remote has none). Initializing… and Calibrating… say
  when the figure can't be trusted yet. Recognize Turns lists the last quarter and half turns XRCKit
  reported (experimental), with the Sensitive, Standard or Strict preset. While Rotation Lab is shown, the
  Motion tab's own charts, values and figure pause.
- **No background mode.** While XRCDemo is suspended (in the background, iPhone locked), it receives nothing.
  If the system holds the remote's notifications and delivers them when the app resumes, their reception
  time is the time of that delivery, not of the press. See XRCKit's *Events and timing*.

## Layout

| Path | Content |
| --- | --- |
| `XRCDemo/XRCDemoApp.swift` | Entry point |
| `XRCDemo/Model/DemoSession.swift` | The mode (physical or virtual), remembered, and the dashboard model of that mode |
| `XRCDemo/Views/RootView.swift` | `XRCDashboard`, the Mode section and the settings |
| `XRCDemo/Views/VirtualRemotePanel.swift` | The Virtual Remote panel and the virtual remote's drawing |
| `Config/` | `XRCDemo.xcconfig` (shared settings), `Info.plist` (AccessorySetupKit keys) |
| `XRCDemoTests/` | Tests of the mode and its settings |
| `../../Sources/XRCKitUI/` | The five tabs and the log (models in `Model/`, views in `Views/`), tested in `../../Tests/XRCKitUITests/` |
