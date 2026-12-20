# Using Screen Images

Show pictures on the remote's 128 × 64 monochrome screen: drawings, symbols, photos or pixels of your own.

## Overview

The remote's screen lights or leaves dark each of its 128 × 64 pixels. ``XRCScreenImage`` holds one such
image; ``XRCScreenImageSource`` turns any picture into one; ``XRCRemote/screen`` sends it. Check
``XRCScreen/supportsImages`` first: firmware 2.1.1 and later show images, the first 2.1 build doesn't, and
a remote without images refuses them with ``XRCError/unsupported(_:)``.

## Send an image in a few lines

```swift
let image = try XRCScreenImage(UIImage(named: "Logo")!)    // fitted, centered, light = lit
try await remote.screen.show(image)
// Later:
try await remote.screen.clear()
```

``XRCScreen/show(_:)-(XRCScreenImage)`` returns once the remote has acknowledged every byte of the image.
Converting a large photo takes some tens of milliseconds: off the main actor, use the asynchronous
variants.

```swift
let image = try await XRCScreenImage.converting(imageData: photoData, conversion: .photo)
try await remote.screen.show(image)
```

`XRCScreenImage` accepts a `CGImage`, image data (PNG, JPEG, HEIC and what Image I/O decodes), a
`UIImage` on iOS and an `NSImage` on macOS.

## Choose how the picture is placed

``XRCScreenImageSource/Layout`` places the picture on the screen:

- ``XRCScreenImageSource/Layout/Scaling-swift.enum/fit`` (the default) shows the whole picture, centered,
  with margins; ``XRCScreenImageSource/Layout/Scaling-swift.enum/fill`` covers the screen and crops what
  overflows; ``XRCScreenImageSource/Layout/Scaling-swift.enum/stretch`` distorts it to 128 × 64;
  ``XRCScreenImageSource/Layout/Scaling-swift.enum/none`` copies it pixel for pixel, centered, for pictures
  drawn for the screen.
- ``XRCScreenImageSource/Layout/rotation-swift.property`` turns it by quarter turns first, for a portrait
  picture on the landscape screen.
- ``XRCScreenImageSource/Layout/transparency-swift.property`` says what transparent areas and margins
  become: black (unlit, the default), white (lit), or ``XRCScreenImageSource/Layout/Transparency-swift.enum/shape``,
  which lights the opaque parts whatever their colour. Use it for symbols and template images.

```swift
let spade = UIImage(systemName: "suit.spade.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 120))!
let image = try XRCScreenImage(spade, layout: .init(transparency: .shape))
```

A picture larger than ``XRCScreenImageSource/maximumSourceSide`` pixels on its long side is reduced first;
each screen pixel then averages the part of the picture it covers, so the result doesn't depend on the
picture's resolution. XRCKit never modifies the picture you pass.

## Choose how grey becomes lit or dark

``XRCScreenImageSource/Conversion`` decides which pixels are lit:

- ``XRCScreenImageSource/Conversion/threshold``: pixels at least this light are lit (0.5 by default, from
  0 to 1; a value outside throws). Inverted, pixels whose level is at most `1 − threshold` are lit.
- ``XRCScreenImageSource/Conversion/dithering-swift.property``: none, Floyd–Steinberg or Atkinson. Dithering
  renders greys as patterns of dots: for photos, not for drawings, text or symbols, whose edges it would
  roughen.
- ``XRCScreenImageSource/Conversion/isInverted``: lights the dark areas, for a dark drawing on a light
  background.
- ``XRCScreenImageSource/Conversion/keepsThinLines``: lights a pixel when any part of what it covers is
  lit, so that lines thinner than a screen pixel survive the reduction.

Three presets cover most pictures: ``XRCScreenImageSource/Conversion/drawing`` (the default),
``XRCScreenImageSource/Conversion/photo`` and ``XRCScreenImageSource/Conversion/lineArt``.

```swift
let image = try XRCScreenImage(cgImage, layout: .init(scaling: .fill), conversion: .photo)
```

## Adjust and preview without converting again

Placing a picture is the slow part; converting the placed picture takes a fraction of a millisecond. Keep
an ``XRCScreenImageSource`` while the user adjusts the settings, and convert it at each change:

```swift
let source = try await XRCScreenImageSource.preparing(imageData: photoData, layout: .init(scaling: .fill))
var conversion = XRCScreenImageSource.Conversion.photo
conversion.threshold = 0.45
let image = try source.image(conversion)
let preview = image.makeCGImage()   // 128 × 64, exactly the pixels sent
```

Show ``XRCScreenImage/makeCGImage(lit:unlit:)`` enlarged without smoothing (in SwiftUI,
`.interpolation(.none)`): it is exactly what the remote receives. ``XRCScreenImageSource/makeCGImage()``
shows the placed picture in grey, before the conversion.

## Draw pixels yourself

Build an image pixel by pixel, from a function or from prepared data:

```swift
let frame = XRCScreenImage { x, y in
    x == 0 || y == 0 || x == XRCScreenImage.width - 1 || y == XRCScreenImage.height - 1
}
var image = XRCScreenImage()
image[64, 32] = true
let fromFile = try XRCScreenImage(bitmap: bitmapData)   // 1024 bytes
```

The bitmap is the screen's own format: 64 rows from the top, 16 bytes each; in each byte, bit 0 is the
leftmost of its 8 pixels; a set bit is lit. A bitmap of any other length throws.

## Follow the transfer

An image takes 1024 bytes, sent in several Bluetooth writes, each acknowledged by the remote: as many
bytes per write as one Bluetooth packet carries on the connection (``XRCScreenImageTransfer/packetLength``,
512 at most), so usually between 2 and 6 writes.
``XRCScreen/transfer`` describes the image being sent; ``XRCScreen/pending`` the content waiting for its
turn:

```swift
if let transfer = remote.screen.transfer {
    ProgressView(value: transfer.progress)
}
```

Screen requests are handled one at a time, in order, at least 200 ms apart, and not while a playback
requested through ``XRCRemote/haptics`` is in progress (firmware 2.1.x draws nothing while it vibrates).
An image transfer, once started, is completed: a text, an image or ``XRCScreen/clear()`` requested
meanwhile waits for it. A request still waiting when a newer one arrives isn't sent, and its call throws
``XRCError/superseded``.

## Handle errors

```swift
do {
    try await remote.screen.show(image)
} catch .superseded {
    // A newer request replaced this one.
} catch .unsupported(.screenImage) {
    // This remote's firmware doesn't show images.
} catch {
    show(error)
}
```

- ``XRCError/cancelled``: the calling task was cancelled. Before the first write, nothing is sent; during
  the transfer, XRCKit stops between two writes, and the remote never draws the incomplete image: it keeps
  showing what it showed. The next image starts by discarding the incomplete one.
- ``XRCError/notConnected``: the connection ended. Nothing is sent again after a reconnection, so a
  stale image never appears: show it again if it is still relevant.
- ``XRCError/busy``: the remote refused a write because it was busy.
- ``XRCError/timedOut`` or ``XRCError/communicationFailed(_:)``: a write wasn't acknowledged. If it was
  the last one, it may still have reached the remote, which then draws the image; otherwise the remote
  keeps showing what it showed. ``XRCScreen/lastContent`` keeps the previous content either way: show
  the image again if it matters.
- ``XRCError/invalidArgument(_:)`` when converting: the data isn't an image, a bitmap doesn't hold 1024
  bytes, or a setting is out of range.

## What XRCKit knows, and what it doesn't

The remote never reports what its screen shows. ``XRCScreen/lastContent`` is the last text or image the
remote acknowledged on this connection, not what it displays:

- The remote draws an image once it has received all of it. With firmware 2.1.x, while it vibrates, it
  draws later; a remote flooded with commands can drop the drawing silently.
- An image replaces the whole screen, and so does a text. ``XRCRemote/lastScreenText`` becomes `nil` once an
  image is shown.
- ``XRCScreen/lastContent`` becomes `nil` when the connection ends. Firmware 2.1.1 and later clear the
  screen then.

## The screen's limits

- 128 × 64 pixels, lit or dark: no grey, no colour. Small text, thin lines and fine detail are lost when a
  picture is reduced; draw for the screen when you can.
- The screen's orientation and the lit colour depend on the hardware: check images on a remote.
- A QR code needs whole pixels per module and a margin. XRCKit sends exactly the pixels you build, but
  whether a camera reads a QR code from the real screen depends on its size and contrast: check it on a
  remote before relying on it.
