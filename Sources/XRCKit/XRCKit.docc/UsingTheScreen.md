# Using the Screen

Show short texts and card suits on the remote's screen, and know what XRCKit can't tell you about it.

## Overview

Current XRC remotes have a small monochrome screen. Check ``XRCCapabilities/supports(_:)`` with
``XRCFeature/screenText`` before relying on it: a remote without a screen refuses texts with
``XRCError/unsupported(_:)``.

```swift
let text = try XRCScreenText("A♥ 7♣")
try await remote.screen.show(text)
// Later:
try await remote.screen.clear()
```

``XRCRemote/showText(_:)`` and ``XRCRemote/clearScreen()`` do the same. The screen also shows pictures:
see <doc:UsingScreenImages>.

## Build a text

``XRCScreenText`` checks a text when you create it and never alters it:

- Printable ASCII characters (U+0020 to U+007E), except `{` and `}`.
- Line breaks (`\n`).
- The card suits `♠` `♥` `♦` `♣`, drawn as symbols. Build them from a string, or from
  ``XRCScreenText/Element`` values when the suit comes from your model:

```swift
let card = try XRCScreenText([.text("10"), .suit(.diamonds)])
```

Anything else (accents, emoji, tabs) throws ``XRCError/invalidArgument(_:)``, so that the audience never
sees a character you didn't choose.

## Convert text from users

Names and words typed by a user often contain accents and typographic punctuation: the iOS keyboard turns
`'` into `’` and `--` into `—`. When an approximation is acceptable, ask for a conversion explicitly:

```swift
let text = try XRCScreenText(converting: "Élodie’s “Prédiction”")
// text.description == "Elodie's \"Prediction\""
```

``XRCScreenText/init(converting:)`` removes accents (`é` → `e`), spells out ligatures (`œ` → `oe`,
`ß` → `ss`), replaces curly quotes, dashes, ellipses and special spaces with ASCII, and keeps the four suits.
It checks the size afterwards: the converted text can be longer than the original. Characters without an
ASCII equivalent (emoji, other scripts, `€`, `{`, `}`) still throw. Removing accents can change a word's
meaning, so show the user ``XRCScreenText/description``, which is what the remote will draw.

In a text field meant for the screen, you can also turn off smart punctuation (the `smartQuotesType` and
`smartDashesType` text input traits in UIKit), so that the keyboard types the ASCII characters themselves.

A text takes at most ``XRCScreenText/maximumByteCount`` bytes: one per character or line break, three per
suit.

## How the remote draws it

- Each text replaces the whole screen, an image included. ``XRCScreenText/blank`` and
  ``XRCScreen/clear()`` show nothing.
- One bold font, about 14 pixels high, left-aligned. About two lines fit; lines wrap between words, and a
  word wider than the screen is cut. What doesn't fit isn't drawn. XRCKit doesn't know the font's metrics:
  it can't tell whether a text fits, so keep texts short and check them on a remote.
- Keep a card's rank and suit together (`10♦`, not `10 ♦`) so that wrapping never separates them.

## What XRCKit knows, and what it doesn't

The remote never reports what its screen shows. ``XRCScreen/show(_:)-(XRCScreenText)`` returns once the
remote has accepted the text; ``XRCRemote/lastScreenText`` is the last text accepted on the current
connection (``XRCScreen/lastContent`` also covers images). Neither proves the text is on the screen:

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

Texts and images are written one at a time, at least 200 ms apart. The remote takes one command at a time from a
small queue shared by every command, and reports neither when a text is drawn nor when it drops one: the
interval is a safety margin chosen by XRCKit, not a measured limit of the remote. A text
sent while a playback requested through ``XRCRemote/haptics``, ``XRCRemote/vibrate(_:)`` or
``XRCRemote/identify()`` is in progress waits for its end, as the remote reports it (or XRCKit's time limit,
see <doc:UsingHaptics>), when the remote can draw again; a text sent during an image transfer waits for
its end. When you send texts faster, for example on every keystroke, the latest one wins: a text still
waiting when a newer one arrives isn't sent, and its call throws ``XRCError/superseded``. Treat that error
as normal in a live preview:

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
