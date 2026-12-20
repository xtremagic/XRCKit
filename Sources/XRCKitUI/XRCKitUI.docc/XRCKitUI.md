# ``XRCKitUI``

A ready-made SwiftUI interface for an XRC remote: the example app's five tabs and its event log, for any
app.

## Overview

XRCKitUI shows one `XRCRemote` in a tab view: **Remote** (choosing, connecting, firmware, capabilities,
Identify), **Live Events** (button, magnet, taps, tap mode), **Haptics** (vibrations, the effect library, a
pattern editor, predefined patterns, Loop), **Screen** (texts, images including the 52 playing cards, and a drawing) and **Motion** (sensors, a 3D figure that
follows the remote, charts, turn recognition and Rotation Lab, both experimental). A log button on every tab opens the event log, which can be copied and shared. Everything it
does goes through XRCKit's public API.

```swift
import SwiftUI
import XRCKit
import XRCKitUI

@main
struct MyApp: App {
    @State private var model = XRCDashboardModel(remote: XRCRemote())

    var body: some Scene {
        WindowGroup {
            XRCDashboard(model: model)
        }
    }
}
```

XRCKitUI is a separate, optional product for iOS 18 or later; on other platforms the module is empty. It
depends on XRCKit only, and XRCKit never depends on it: an app that links only XRCKit contains none of it.

### One remote, one model

Create one ``XRCDashboardModel`` for a remote and keep it as long as the dashboard shows that remote. The
model logs connection, Bluetooth and device changes, and while the Live Events tab is shown it consumes the
remote's event stream, counting and logging events. ``XRCDashboardModel/onEvent`` passes on the events Live
Events records, so only while that tab is shown; an app that needs every event opens its own stream with
`remote.events(maximumAge:taps:)`. ``XRCDashboardModel/tapMode`` tells how Live Events receives taps. Call
``XRCDashboardModel/close()`` before replacing the model; pass the old model as `continuing` to keep its
log. `close()` turns the model's sensors and turn recognition off and ends its event stream; from then on
the model sends nothing, writes nothing to the log but your own ``XRCDashboardModel/addLogEntry(_:details:isFailure:)``
entries, and leaves the remote's connection to the next model, which reconnects it if it continues the same
remote. Calling `close()` again does nothing.

### Only the tab in use works

Each tab is a test of one feature, and only the tab shown does its work. A hidden tab records no events,
runs no sensor and animates nothing; its settings, selections and results stay, and it picks up as soon as it
is shown again, without replaying what happened meanwhile. The same holds while the app is in the
background, and while ``XRCDashboardModel/isCovered`` is set: set it while your app shows its own screen over
the dashboard (a sheet or a full-screen cover of its own), and back to `false` when that screen goes away. A
tab's own sheets and pushed screens don't count as leaving it.

What doesn't depend on the tab goes on: the connection, Auto Connect and Release in Background, the log of
connections and errors, and operations already started (a vibration plays to its end, a screen write
finishes). Coming back to Screen sends nothing; leaving it never clears the remote's screen. A reconnection
never restarts a hidden tab's work. Coming back to Motion starts it afresh: the gyroscope's offset is measured
again while the remote is still, the current heading becomes the reference, and the charts start empty.

### Adding your app's features

``XRCDashboard`` takes two optional views: `toolbar`, one item at the trailing end of every tab's
navigation bar, after the tab's own button, and `remoteSection`, sections at the top of the Remote tab. Without them, the dashboard
shows nothing in their place.

```swift
XRCDashboard(model: model) {
    Button("Tools", systemImage: "wrench.and.screwdriver") { isShowingTools = true }
}
```

Your app's own log lines go to the same log with ``XRCDashboardModel/addLogEntry(_:details:isFailure:)``.
While an operation of yours needs the remote to itself, set ``XRCDashboardModel/exclusiveOperation`` to
one short sentence describing it. The dashboard then sends nothing to the remote and leaves its connection
as it is: Choose Remote, Connect, Disconnect, Forget, Identify, vibrations, patterns and effects, screen
texts and images, and turning a sensor or turn recognition on are refused, their controls are disabled and
show your sentence, and the remote isn't released in the background. Turning a running sensor off, opening a
pattern in the editor or adding an effect stay available: they send nothing new. Events, state and the log go on.
Set it back to `nil` when the operation ends, whatever its outcome; if the app is in the background then,
the remote is released as it would have been.

### Connection settings

Pass an ``XRCDashboardSettings`` to show **Auto Connect** and **Release in Background** in the Remote tab.
They are stored in `UserDefaults` under the key prefix you choose. Auto Connect is
`XRCConfiguration.connectsAutomatically`: create the remote with the stored value, a change applies at the
next launch. Release in Background lets go of the remote while the app is in the background (`pause()`)
and reconnects when it comes back (`resume()`). Without settings, the remote is released in the background.
A sentence of your own can end the settings' explanation (`note:`).

A remote made by XRCKitTesting's simulator is recognized as virtual: the dashboard says so, hides the
connection settings and never releases it in the background.

### The Motion tab's figure

The figure is seen from the front, looking down at it, with no turn added: lying flat after Reset
Orientation, the remote points straight up the screen. It combines the gyroscope and the accelerometer. Tilt is absolute, from gravity. The turn around the
vertical is relative: the remote has no compass, so the figure measures the gyroscope's offset while the
remote is still, then counts turns from where it was when the sensors started or when the user taps Reset
Orientation. A very slow, perfectly steady turn can't be told from that offset.

Every reading reaches the figure, about 20 per second for each sensor. The charts and the values under them
are redrawn at most 10 times per second, a value only when its text changes, so the tab stays light while
it is shown; what the user does, the position, Still and Calibrating… show at once.

### Rotation Lab

Rotation Lab (experimental), opened from the Motion tab, lets a developer explore rotation measurement and turn detection
without writing code. A dial shows the angle turned around the vertical since Reset (clockwise positive,
from the same estimator as the figure), whether the remote is still or moving, and the turns XRCKit
recognizes (experimental; `XRCTurnDetector`, with the Standard, Strict or Sensitive preset): direction, size (quarter,
half or other, as `XRCTurn.Size`), estimated angle and duration, with counts by direction. A recognized turn's angle is an
estimate: it can differ from the dial by a few degrees.

While Rotation Lab is shown it is the only consumer of the sensors: the Motion tab's charts, values and
figure pause, and its switches stay as the user left them. Leaving Rotation Lab, switching tabs or going to
the background stops its sensors; its results stay, and it starts from a new reference when shown again.

### Screen drawing

The Screen tab's Drawing canvas has the remote screen's 2:1 ratio; its preview is the 128 × 64 image XRCKit's
conversion makes, the one sent. Send Drawing sends it once. With Auto Send on, the drawing is sent when a stroke
ends (pen or eraser) and after Undo and Redo, never during a stroke, through XRCKit's screen queue (one image
written at a time, at least 200 ms apart, the newest waiting one replacing an older one, an image equal to the
remote's last one never sent again). Turning Auto Send on, loading the saved drawing, Clear Drawing, Invert and a
reconnection send nothing. Auto Send turns off when the drawing is no longer shown, on a disconnection or during
an exclusive operation, and never turns on by itself. The drawing is saved in the app's
`Application Support/ScreenDrawing.json` a second after the last change and when the app goes to the background;
a file it can't read is moved aside, never overwritten. Clear Drawing never clears the remote's screen.

### Haptic loop

With Loop on, a vibration, effect or pattern played from the Haptics tab repeats: each play starts Interval after
the end the remote reports for the previous one, so plays never overlap. Stop, another play, an error, a
disconnection, an exclusive operation or leaving the tab ends the loop; nothing restarts it but the user. A
vibration the remote has already accepted always finishes.

### Choosing a remote

Choose Remote follows the remote's selection mode: in `.automatic` mode it shows the system's accessory
picker (`select()`); in `.coreBluetooth` mode it opens a list of nearby remotes, strongest first, with the
one whose button is held marked (`nearbyRemotes()`, `select(_:)`).

## Topics

### Showing a remote

- ``XRCDashboard``
- ``XRCDashboardModel``

### Settings

- ``XRCDashboardSettings``
