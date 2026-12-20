<p align="center">
  <img src="../../Documentation/Assets/xrckit-icon.png" width="128" height="128" alt="XRCDemo icon">
</p>

<h1 align="center">XRCDemo</h1>

<p align="center">The example app of <a href="../../README.md">XRCKit</a>.<br>Every feature of the SDK, with a physical XRC remote or a virtual one.</p>

### Connection & Interaction

<p align="center">
  <a href="../../Documentation/Screenshots/remote.webp"><img src="../../Documentation/Screenshots/remote.webp" width="31%" alt="Remote tab: the connected XRC remote, the Physical and Virtual modes, and the connection controls"></a>
  <a href="../../Documentation/Screenshots/live-events.webp"><img src="../../Documentation/Screenshots/live-events.webp" width="31%" alt="Live Events tab: the button state, the magnet, and tap and double-tap counters"></a>
  <a href="../../Documentation/Screenshots/haptics.webp"><img src="../../Documentation/Screenshots/haptics.webp" width="31%" alt="Haptics tab: a vibration's strength and duration, with Loop"></a>
</p>

### Haptics & Display

<p align="center">
  <a href="../../Documentation/Screenshots/pattern-editor.webp"><img src="../../Documentation/Screenshots/pattern-editor.webp" width="31%" alt="Pattern Editor: a custom haptic pattern on a timeline, with its steps"></a>
  <a href="../../Documentation/Screenshots/screen-playing-card.webp"><img src="../../Documentation/Screenshots/screen-playing-card.webp" width="31%" alt="Screen tab: the Ace of Clubs and its preview on the remote's screen"></a>
  <a href="../../Documentation/Screenshots/screen-drawing.webp"><img src="../../Documentation/Screenshots/screen-drawing.webp" width="31%" alt="Screen tab: a PencilKit drawing and its preview on the remote's screen"></a>
</p>

### Motion & Sensors

<p align="center">
  <a href="../../Documentation/Screenshots/motion-orientation.webp"><img src="../../Documentation/Screenshots/motion-orientation.webp" width="31%" alt="Motion tab: sensor switches and a 3D figure of the remote that follows its orientation"></a>
  <a href="../../Documentation/Screenshots/motion-charts.webp"><img src="../../Documentation/Screenshots/motion-charts.webp" width="31%" alt="Motion tab: accelerometer and gyroscope charts on three axes"></a>
  <a href="../../Documentation/Screenshots/rotation-lab.webp"><img src="../../Documentation/Screenshots/rotation-lab.webp" width="31%" alt="Rotation Lab: a dial with the angle turned and turn detection presets"></a>
</p>

## The Five Tabs

| Tab | What you can do |
| --- | --- |
| **Remote** | Choose a remote, connect, disconnect or forget it, and see its firmware and capabilities. |
| **Live Events** | Watch the button, the magnet, taps and double taps as they arrive, in Exclusive or Immediate tap mode. |
| **Haptics** | Play vibrations, predefined patterns and library effects, build your own in the Pattern Editor, and repeat them with Loop and Interval. |
| **Screen** | Send text with card suits, any of the 52 playing cards, a photo, or a drawing, with an exact preview of the 128 × 64 screen. |
| **Motion** | Switch the accelerometer and gyroscope on, follow the remote's orientation in 3D and its readings on charts, and open Rotation Lab. |

The log button, at the top left of every tab, lists events, commands and their results. Only the tab on screen works: a hidden tab records no events and runs no sensor.

The interface is `XRCDashboard`, from the XRCKitUI product. The app adds the Mode setting and the Virtual Remote panel.

## Run the App

1. Open `Examples/XRCDemo/XRCDemo.xcodeproj` in Xcode 26 or later. It uses the package from this repository.
2. Choose the **XRCDemo** scheme and run.

### With a Physical Remote

To run on an iPhone or iPad with iOS 18 or later, create `Config/Signing.local.xcconfig` (Git ignores it):

```
DEVELOPMENT_TEAM = ABCDE12345
XRCDEMO_BUNDLE_IDENTIFIER = com.yourcompany.XRCDemo
```

In the Remote tab, choose **Physical**, then **Choose Remote…**. The system accessory picker lists nearby remotes; the app needs no Bluetooth permission. XRCDemo remembers the remote, reconnects to it automatically, and releases it while in the background.

A connected remote stops advertising: close any other app connected to it first.

### With a Virtual Remote

In the Remote tab, choose **Virtual**. No hardware, Bluetooth or permission is needed, so this works in the iOS Simulator.

The purple **Virtual** button opens a panel that plays the remote: the button, the magnet, taps, orientation, turns and range. It also shows the virtual screen and vibrations. The virtual remote behaves like firmware 2.1.2, but it proves nothing about a real one: test on hardware before you release.

## Experimental Features

- **Turns.** Quarter and half turns are recognized from the gyroscope, with three presets: Sensitive, Standard and Strict. Their thresholds come from a single calibration.
- **Rotation Lab.** Shows the angle turned since a reference and the turns recognized, to explore rotation without writing code.

## Tests

```sh
xcodebuild test -project Examples/XRCDemo/XRCDemo.xcodeproj -scheme XRCDemo \
  -destination 'platform=iOS Simulator,name=iPhone 17e' -parallel-testing-enabled NO
```

These tests cover the app's own model. The interface's tests belong to XRCKitUI, in the package's `XRCKit-Package` scheme.
