# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## 0.5.0 — 2026-12-20

The public API of XRCKit, XRCKitUI and XRCKitTesting is the same as in 0.4.0. An app that uses only the
public API builds and behaves as before.

### Compatibility

- Earlier versions (0.2.0 to 0.4.0) are no longer available. Depend on 0.5.0:
  `.upToNextMinor(from: "0.5.0")` or an exact 0.5.0.
- Removed an undocumented SPI, `@_spi(XRCMaintenance)`, which was never part of the public API. Code that
  imported it no longer builds. To take the remote over for a while, use `pause()` and `resume()`; XRCKitUI's
  dashboard steps aside meanwhile with `exclusiveOperation`.
- XRCKitTesting: removed two `package` hooks used only by XRCKit's own tests. They were never visible
  outside the package.

### Changed

- New README and example app guide, with screenshots of XRCDemo.

## Earlier versions

A summary of earlier versions. They are no longer available.

### 0.4.0 — 2026-12-19

- Added **XRCKitUI**, an optional library product (iOS 18 or later): the example app's SwiftUI interface,
  `XRCDashboard` and `XRCDashboardModel`, in five tabs (Remote, Live Events, Haptics, Screen, Motion) with
  an event log. An app can add a toolbar item, Remote sections and log entries, follow recorded events
  (`onEvent`), reserve the remote for an operation of its own (`exclusiveOperation`), say when its own
  screen covers the dashboard (`isCovered`), hand the remote over to a new model (`close()`, `continuing:`)
  and show connection settings (`XRCDashboardSettings`). Only the tab in use works.
- The dashboard adds, among others, Screen › Drawing (PencilKit, Auto Send), the 52 playing cards, Haptics
  › Loop and Interval, a 3D figure of the remote in Motion, and Rotation Lab (experimental).
- No change to the public API of XRCKit and XRCKitTesting. Documentation of haptic playback times and of
  firmware 2.1.x's end pulse.
- XRCDemo's interface moved into XRCKitUI; the app keeps its Virtual Remote mode.

### 0.3.1 — 2026-12-18

- Fixed: `select()` failed without showing the system picker in an app that holds the Bluetooth
  permission granted at the system prompt (AccessorySetupKit error 550). XRCKit now creates no Bluetooth
  manager before the picker and releases the one it uses while the picker is open, reconnecting afterwards
  unless the app disconnected or paused meanwhile.
- Fixed: `start()`, `resume()` and the automatic connection wait for the picker to close.
- Changed: with `isLoggingEnabled`, the system's error is logged when the picker fails.

### 0.3.0 — 2026-12-18

- Added: the Apache License 2.0 (`LICENSE`, `NOTICE`).
- Added, experimental: turn recognition (`XRCMotion.turns(settings:)`, `XRCTurn`, `XRCTurnSettings` with
  the `.standard`, `.strict` and `.sensitive` presets, `XRCTurnDetector`) and `XRCRotationTracker`.
- Added: `XRCConfiguration.connectsAutomatically` (default true), `pause()` and `resume()`, and the
  Staying Connected article.
- Behavior change: creating an `XRCRemote` that remembers a remote connects to it; `disconnect()` is
  remembered between launches.
- Behavior change: motion axes are the chip's, with the remote's face on its screen side; `x` and `z`,
  `XRCOrientation.up` and rotation rates change sign compared with 0.2.

### 0.2.0 — 2026-12-16

- Support for firmware 2.1.x and the 2.2 protocol, detected at each connection; `device`
  (`XRCDeviceInfo`, `XRCFirmwareSupport`, `XRCCapabilities`).
- `XRCEvent` became a struct (kind, reception and physical times, sequence); magnet, tap and double-tap
  events; `XRCTapMode`.
- Haptics (`remote.haptics`): vibration and library-effect patterns, 15 predefined patterns, playback
  state and capabilities.
- Screen (`remote.screen`): texts with card suits (`XRCScreenText`) and 128 × 64 images
  (`XRCScreenImage`, `XRCScreenImageSource`) with observable transfers.
- Motion (`remote.motion`): accelerometer and gyroscope readings, orientation with hysteresis.
- XRCKitTesting: `XRCSimulator`, `XRCVirtualRemote`, `XRCVirtualFirmware`, `XRCVirtualClock` and related
  types; the `Examples/XRCDemo` example app.
- Removed: `firmwareVersion` (use `device?.firmwareVersion`), `isFirmwareUpdateRequired`,
  `XRCError.firmwareUpdateRequired`, and the extension point for add-on packages.

### 0.1.0 (development, never tagged)

- `XRCRemote`: selection (AccessorySetupKit or Core Bluetooth), connection, automatic reconnection to the
  selected remote only, button events, `vibrate(_:)` and `identify()`.
