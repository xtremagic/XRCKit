# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## 0.5.0 — 2026-12-20

The first release of XRCKit's new public history. Earlier versions (0.2.0, 0.3.0, 0.3.1 and 0.4.0) are no
longer published: apps that depend on them must move to 0.5.0, with `.upToNextMinor(from: "0.5.0")` or an
exact 0.5.0. Their changes are summarized under [Earlier versions](#earlier-versions).

The public API of XRCKit, XRCKitTesting and XRCKitUI is the same as in 0.4.0: an app that uses only the
public API builds and behaves as before. Checked with `swift package diagnose-api-breaking-changes` against
0.4.0, which reports only the removals listed below, none of them public.

Tested on the Mac and on the iOS Simulator with virtual remotes; the example app builds in Debug and
Release. This release wasn't checked again on a real remote: it only removes code that the public API
didn't use.

### Removed

- **Breaking for code that imported the SPI:** the maintenance SPI, `@_spi(XRCMaintenance)`:
  `XRCRemote.beginMaintenanceSession()` and `XRCMaintenanceSession`, which gave raw access to the
  characteristics of a connected remote. It was never part of XRCKit's public API (undocumented, outside
  Semantic Versioning, not a security boundary), and no replacement is offered. Code that imported XRCKit
  with `@_spi(XRCMaintenance)` no longer builds. An app that needs the remote to itself for a while lets go
  of it with `pause()` and takes it back with `resume()`; XRCKitUI's dashboard stays out of the way
  meanwhile with `exclusiveOperation`.
- What existed only for that SPI, inside the engine: commands refused with `XRCError.busy` and motion
  streams held back while a session was open, and the notifications shared with it. Public commands,
  events, motion streams and their states behave as before.
- XRCKitTesting: `XRCVirtualRemote.extraWriteHandler` and `XRCVirtualRemote.onLinkEnded`, two `package`
  hooks used only by XRCKit's own tests of that SPI. They were never visible outside this package.

### Changed

- Documentation: `XRCError.busy` is no longer described as "the remote is reserved for another operation"
  (`vibrate(_:)`, `haptics.play(_:)`, `screen.show(_:)`, *Using Screen Images*).
- Tests: the dashboard's tests of `exclusiveOperation` take the remote over with `pause()` and `resume()`;
  a test of motion streams across `pause()` and `resume()` is added. The client package fixture checks the
  public API only.

### Security

- Nothing in this release changes what the remote's firmware accepts. See
  [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md): firmware 2.1.x accepts
  unsigned firmware updates, and `isUpdateRecommended` is true on it.

## Earlier versions

A summary of the versions published before 0.5.0. They are no longer available.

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
