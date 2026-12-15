# Using the Screen

Show short texts and card suits on the remote's screen, and know what XRCKit can't tell you about it.

## Overview

Current XRC remotes have a small monochrome screen. Check ``XRCCapabilities/supports(_:)`` with
``XRCFeature/screenText`` before relying on it: a remote without a screen refuses texts with
``XRCError/unsupported(_:)``.

```swift
let text = try XRCScreenText("A♥ 7♣")
try await remote.showText(text)
// Later:
try await remote.clearScreen()
```

## Build a text

``XRCScreenText`` checks a text when you create it and never alters it:

- Printable ASCII characters (U+0020 to U+007E), except `{` and `}`.
- Line breaks (`\n`).
- The card suits `♠` `♥` `♦` `♣`, drawn as symbols. Build them from a string, or from
  ``XRCScreenText/Element`` values when the suit comes from your model:

```swift
let card = try XRCScreenText([.text("10"), .suit(.diamonds)])
```

Anything else (accents, emoji, tabs) throws ``XRCError/invalidArgument(_:)``: convert it yourself, for
example by removing accents, so that the audience never sees a character you didn't choose.

A text takes at most ``XRCScreenText/maximumByteCount`` bytes: one per character or line break, three per
suit.

## How the remote draws it

- Each text replaces the whole screen. ``XRCScreenText/blank`` and ``XRCRemote/clearScreen()`` show
  nothing.
- One bold font, about 14 pixels high, left-aligned. About two lines fit; lines wrap between words, and a
  word wider than the screen is cut. What doesn't fit isn't drawn. XRCKit doesn't know the font's metrics:
  it can't tell whether a text fits, so keep texts short and check them on a remote.
- Keep a card's rank and suit together (`10♦`, not `10 ♦`) so that wrapping never separates them.

## What XRCKit knows, and what it doesn't

The remote never reports what its screen shows. ``XRCRemote/showText(_:)`` returns once the remote has
accepted the text; ``XRCRemote/lastScreenText`` is the last text accepted on the current connection. Neither
proves the text is on the screen:

- With firmware 2.1.x, the remote acknowledges the text before drawing it. While it plays a vibration it
  draws nothing; the text appears when the vibration ends.
- With firmware 2.1.x, a remote flooded with commands can drop one silently, after accepting it. XRCKit
  spaces screen texts and holds them during the vibrations it requested, which makes it unlikely; other
  commands sent in bursts can still fill the remote's queue.
- ``XRCRemote/lastScreenText`` becomes `nil` when the connection ends. Firmware 2.1.1 and later clear
  the screen then; earlier firmware keeps the last text.
- ``XRCRemote/identify()`` shows the remote's name for a few seconds, then clears it unless your app wrote
  a text meanwhile. ``XRCRemote/lastScreenText`` follows those changes.

## Fast updates

Texts are written one at a time, at least 200 ms apart: the remote needs about that long to redraw. A text
sent while a vibration requested with ``XRCRemote/vibrate(_:)`` or ``XRCRemote/identify()`` plays waits for
its end, when the remote can draw again. When you send texts faster, for example on every keystroke, the
latest one wins: a text still waiting when a
newer one arrives isn't sent, and its call throws ``XRCError/superseded``. Treat that error as normal in a
live preview:

```swift
do {
    try await remote.showText(text)
} catch .superseded {
    // A newer text replaced this one.
} catch {
    show(error)
}
```

A text waiting when the connection ends throws ``XRCError/notConnected``; nothing is sent after a
reconnection. Send the text again when ``XRCRemote/connectionState`` is
``XRCConnectionState/connected``.
