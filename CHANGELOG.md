# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## 0.5.0 — 2026-12-20

First public release.

### Added

- **XRCKit**: `XRCRemote` chooses a remote (system accessory picker or your own list of nearby remotes),
  connects to it and reconnects to it only. It describes the connected remote in `device` and can be
  paused and resumed.
- Events: button, magnet, tap and double tap, as an async stream, with reception times (`XRCEvent`,
  `XRCTapMode`).
- Haptics (`remote.haptics`): vibrations, ready-made patterns, the haptic chip's effect library and custom
  patterns, checked before they are sent, with playback state.
- Screen (`remote.screen`): short texts with card suits (`XRCScreenText`) and 128 × 64 images
  (`XRCScreenImage`) with an exact preview.
- Motion (`remote.motion`): accelerometer and gyroscope readings in physical units, and orientation.
- Experimental: turn recognition (`XRCMotion.turns(settings:)`, `XRCTurnDetector`) and relative rotation
  (`XRCRotationTracker`).
- **XRCKitUI** (optional): `XRCDashboard` and `XRCDashboardModel`, a ready-made SwiftUI dashboard in five
  tabs (Remote, Live Events, Haptics, Screen, Motion) with an event log, which an app can extend.
- **XRCKitTesting**: `XRCSimulator`, virtual remotes and a virtual clock, to test and preview without
  hardware, running XRCKit's real engine.
- The example app **XRCDemo**, with a physical or a virtual remote.
- DocC documentation for the three products.

### Requirements and compatibility

- iOS 18 or later, Swift 6.2 (Xcode 26).
- XRC remotes with firmware 2.1.x. See [Firmware Compatibility](Sources/XRCKit/XRCKit.docc/FirmwareCompatibility.md)
  for what each firmware supports.
- Depend on `.upToNextMinor(from: "0.5.0")` or an exact version: before 1.0, a minor version may break
  the API.

### Known limitations

- Turn recognition, relative rotation and XRCKitUI's Rotation Lab are experimental: their thresholds may
  change in any 0.x release.
- The remote's screen content is never reported back.
- The Simulator has no Bluetooth: use XRCKitTesting's virtual remotes there.
