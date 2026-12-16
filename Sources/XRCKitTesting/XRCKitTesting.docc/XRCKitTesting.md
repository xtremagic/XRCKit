# ``XRCKitTesting``

Develop and test an XRC app without a remote: virtual remotes that run XRCKit's real engine, in tests,
SwiftUI previews and demos.

## Overview

XRCKitTesting replaces Core Bluetooth with a model of the remote's firmware. Everything else is XRCKit's
own code: selection, connection, reconnection, events and tap arbitration, commands and their checks,
screen transfers, motion streams, errors and timeouts. A defect in your app, or in XRCKit, shows up with a
virtual remote as it would with a real one.

```swift
import XRCKit
import XRCKitTesting

let simulator = XRCSimulator()
let virtualRemote = simulator.addRemote()
let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

virtualRemote.doubleTap()
```

XRCKitTesting works offline: no account, no server, no key, no Bluetooth permission, and no real remote is
ever contacted. It is a separate product: an app that links only XRCKit contains none of it.

> Important: A simulation is not a test on hardware. Virtual remotes reproduce what is known of firmware
> 2.1.2 from its source; timings, the feel of a vibration and the radio are approximations. Test on a real
> remote before you release.

## Topics

### Essentials

- <doc:QuickStart>
- <doc:TestingWithVirtualRemotes>
- <doc:SimulationFidelity>

### The environment

- ``XRCSimulator``
- ``XRCVirtualClock``

### Virtual remotes

- ``XRCVirtualRemote``
- ``XRCVirtualFirmware``
- ``XRCVirtualScreen``
- ``XRCVirtualHapticPlayback``
- ``XRCVirtualRefusal``

### Motion

- ``XRCMotionScenario``
