# XRCDemo

XRCDemo is the example app of XRCKit. It shows how an app chooses an XRC remote, connects to it, follows its
button, magnet and taps, plays haptics (vibrations, predefined and custom patterns, library effects), sends
`identify()`, screen texts and images, and follows the remote's motion. It uses XRCKit's public API only, from this repository's package.

## Open and run

1. Open `Examples/XRCDemo/XRCDemo.xcodeproj` in Xcode 26 or later. Xcode resolves XRCKit from the
   repository's root (`../..`); there is no other dependency.
2. In the Simulator, choose the **XRCDemo** scheme and run. The Simulator has no Bluetooth: the app runs, and
   choosing a remote reports that Bluetooth is unavailable.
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

## What it shows

| Tab | Content | XRCKit API |
| --- | --- | --- |
| Remote | Bluetooth state, Choose Remote…, Connect, Disconnect, Forget, firmware version and support, capabilities, Identify Remote | `availability`, `select()`, `start()`, `disconnect()`, `forget()`, `connectionState`, `selection`, `device`, `lastDisconnection`, `identify()`, `isVibrating` |
| Live Events | The button (pressed, released or unknown), the magnet, taps and double taps, a counter per event; the tap mode (Exclusive or Immediate) | `isButtonPressed`, `isMagnetDetected`, `events(maximumAge:taps:)`, `XRCTapMode` |
| Haptics | Playback state and how the last one ended; a vibration (strength, duration); the 15 predefined patterns with their timeline and length, marked when the remote can't play them; a pattern editor (vibration steps or library effects: add, delete, reorder, slots or steps used, timeline, XRCKit's reasons for a refusal); the effect library by family, searchable; the remote's haptic capabilities | `haptics`, `play(_:)`, `current`, `lastPlayback`, `capabilities`, `supports(_:)`, `version(of:)`, `expectedDuration(of:)`, `XRCHapticPattern`, `XRCHapticStep`, `XRCHapticEffectStep`, `XRCHapticEffect`, `XRCVibration` |
| Screen | **Text**: a text with card suits and line breaks, its size, an approximate preview, Convert to ASCII, Show on Remote, Clear Screen, Live Updates. **Image**: a built-in example or a photo, the original, the exact monochrome preview, scaling, threshold, dithering, invert, reset, Send Image, Clear Screen, the transfer's progress. For both: what was requested, what the remote accepted, and that the actual screen isn't reported | `screen`, `show(_:)`, `clear()`, `lastContent`, `pending`, `transfer`, `supportsImages`, `XRCScreenText`, `XRCScreenText(converting:)`, `XRCCardSuit`, `XRCScreenImage`, `XRCScreenImageSource`, `XRCError.superseded` |
| Motion | Accelerometer and gyroscope switches with their state and rate, the tilt drawn in 3D (no heading), position and Still/Moving, pitch and roll, X/Y/Z charts of the last 6 s, the axes | `motion`, `accelerations()`, `rotationRates()`, `orientationChanges()`, `XRCOrientation`, `XRCSensorState`, `accelerometerRate`, `gyroscopeRate` |
| Log (button at the top left of every tab) | Events, commands, haptic playbacks and how they ended, state changes, newest first; copy, share, clear; the last 500 entries | `XRCEvent.receivedAt`, `occurredAt`, `sequence`, `XRCHapticPlayback.end` |

- **Selection** uses AccessorySetupKit (`NSAccessorySetupKitSupports` and `NSAccessorySetupBluetoothServices`
  in `Config/Info.plist`): the system shows its accessory picker and the app needs no Bluetooth permission.
  See XRCKit's *Choosing a remote*.
- **Nothing happens at launch.** XRCDemo uses Bluetooth only when you choose or connect a remote. A remote
  chosen earlier is shown with a Connect button; it isn't connected automatically. Commands are sent only
  when you tap their button.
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
  The log says how each playback ended: reported by the remote, estimated, not reported in time, or
  connection ended.
- **Motion on demand.** A sensor is on only while its switch is on: XRCKit subscribes when the first stream
  starts and unsubscribes after the last. Positions and Still/Moving changes go to the log; readings don't.
  The orientation is a tilt relative to gravity: the remote has no compass, so the drawing never shows a
  heading.
- **Simulated motion, clearly marked.** In Debug builds only, the launch argument `-XRCDemoSimulatedMotion`
  makes the Motion tab show readings made up by XRCDemo, under a banner saying so, to show the tab without
  a remote. They never reach XRCKit and are never presented as a remote's readings.
- **No background mode.** While XRCDemo is suspended (in the background, iPhone locked), it receives nothing.
  If the system holds the remote's notifications and delivers them when the app resumes, their reception
  time is the time of that delivery, not of the press. See XRCKit's *Events and timing*.

## Layout

| Path | Content |
| --- | --- |
| `XRCDemo/XRCDemoApp.swift` | Entry point |
| `XRCDemo/Model/DemoModel.swift` | The `XRCRemote`, the event stream, the commands and what the log records |
| `XRCDemo/Model/EventLog.swift` | Bounded log and its text export |
| `XRCDemo/Model/Presentation.swift` | Titles, symbols and colours for XRCKit's values |
| `XRCDemo/Views/` | One file per tab, plus shared components |
| `Config/` | `XRCDemo.xcconfig` (shared settings), `Info.plist` (AccessorySetupKit keys) |
| `XRCDemo/Model/MotionMonitor.swift` | The Motion tab: switches, streams, chart history, Debug simulation |
| `XRCDemo/Model/HapticEditor.swift` | The pattern editor's steps and timelines |
| `XRCDemo/Model/ScreenImageEditor.swift`, `ScreenImageExamples.swift` | The Image part: picture, settings, preparation away from the main actor, built-in examples |
| `XRCDemoTests/` | Tests of the event log, the tap mode setting, the screen text and image editors, the pattern editor and the motion switches |
