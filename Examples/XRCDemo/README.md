# XRCDemo

XRCDemo is the example app of XRCKit. It shows how an app chooses an XRC remote, connects to it, follows its
button, magnet and taps, and sends the two commands of XRCKit's API: a vibration and `identify()`. It uses
XRCKit's public API only, from this repository's package.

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

Tests (Swift Testing, the event log only): **Product > Test**, or

```sh
xcodebuild test -project Examples/XRCDemo/XRCDemo.xcodeproj -scheme XRCDemo \
  -destination 'platform=iOS Simulator,name=iPhone 17e' -parallel-testing-enabled NO
```

## What it shows

| Tab | Content | XRCKit API |
| --- | --- | --- |
| Remote | Bluetooth state, Choose Remote…, Connect, Disconnect, Forget, firmware version and support, capabilities, vibration, Identify Remote | `availability`, `select()`, `start()`, `disconnect()`, `forget()`, `connectionState`, `selection`, `device`, `lastDisconnection`, `vibrate(_:)`, `identify()`, `isVibrating` |
| Live Events | The button (pressed, released or unknown), the magnet, taps and double taps, a counter per event; the tap mode (Exclusive or Immediate) | `isButtonPressed`, `isMagnetDetected`, `events(maximumAge:taps:)`, `XRCTapMode` |
| Screen | A text with card suits and line breaks, its size, an approximate preview, Convert to ASCII, Show on Remote, Clear Screen, Live Updates; what was requested, what the remote accepted, and that the actual screen isn't reported | `XRCScreenText`, `XRCScreenText(converting:)`, `XRCCardSuit`, `showText(_:)`, `clearScreen()`, `lastScreenText`, `XRCError.superseded` |
| Log | Events and state changes, newest first; copy, share, clear; the last 500 entries | `XRCEvent.receivedAt`, `occurredAt`, `sequence` |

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
- **Requested is not shown.** The Screen tab separates the text XRCDemo asked for, the text the remote
  accepted (`lastScreenText`), and the actual screen, which the remote never reports. A text that XRCKit
  can't draw is refused with XRCKit's explanation, never altered. With Live Updates, texts typed faster
  than XRCKit sends them are logged as superseded. The text field doesn't replace quotes and dashes with
  typographic ones; Convert to ASCII, off by default, removes accents explicitly.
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
| `XRCDemoTests/` | Tests of the event log, the tap mode setting and the screen text editor |
