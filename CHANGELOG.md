# Changelog

All notable changes to XRCKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/). Before 1.0, minor versions may contain breaking changes.

## [Unreleased] — 0.1.0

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
