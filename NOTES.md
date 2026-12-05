# DGG for Mac

Native macOS client for destiny.gg: SwiftUI windows, AppKit where it's hot. It
started on 2026-12-04 as a copy of [dgg-ios](https://github.com/murdrd00/dgg-ios),
whose NOTES.md covers the protocol, chat, Kick latency, auto volume, whispers and
Glorp sync. The AV1 player and `ChunkRelay` come from
[dgg-tv](https://github.com/murdrd00/dgg-tv). This file covers what's different
on a Mac.

## Starting fast

The view model is built in `DGGApp.init`, so chat's socket is opening while the
window comes up. Nothing loads a web view at launch. A Release build put its
window on screen 0.43s after launch on an M2.

## Chat

An `NSTableView` of plain `NSView` rows. Each row draws its own text with a
TextKit 1 layout manager (`ChatTextView`), with emotes and rainbow names as Core
Animation layers placed over the glyphs, as on iPhone. New lines go in as one
insert at the bottom and one removal at the top. Scrolled back, the lines being
read hold still as old ones leave.

Lines wait while the pointer rests on a name or link, or is pressed in chat, so
what's about to be clicked doesn't move. Right-click a name for Whisper, Mention,
Highlight and Ignore; a link for Open and Copy Link.

## The picture

- A two-finger sideways swipe on the trackpad follows the fingers and shows the
  next embed's name; only going far enough switches. A mouse wheel's sideways
  clicks are ignored, because they'd switch by accident.
- Moving the pointer shows the controls; they and the pointer hide after 2.5s.
  A click toggles them, a double click goes full screen. The controls sit on the
  same line as the window's own buttons, like a title bar: the stream's name
  just after them, the buttons and close at the far end. The window's buttons
  come and go with them, as in QuickTime.
- Pinch zooms the picture about the fingers, up to 5x, and a two-finger double
  tap goes to 2x and back. Zoomed, two fingers move the picture instead of
  switching stream, never past its edge. It stays inside the player, so chat
  beside it is never covered, and a new stream starts unzoomed.
- Once the picture has been clicked, ← → switch embeds, space pauses, F is full
  screen. The Stream menu has the same with ⌥⌘ ← →, ⌥⌘P and ⇧⌘A (audio only),
  for while typing.
- The picture has its own volume, apart from the Mac's.
- Picture in Picture when minimized floats the video when the window is
  minimized or the app hidden.
- Video keeps the display awake. Audio only doesn't.

## AV1

AngelThump sends AV1. Only M3 and later decode it in hardware
(`VTIsHardwareDecodeSupported` is false on an M2), and AVPlayer on an M2 sat
loading forever rather than failing. Without hardware, it plays through the TV
app's `AV1Player`: dav1d in software, fed by `ChunkRelay` on 127.0.0.1, which is
why the app has the network server entitlement. On an M2, Debug build, it ran at
about 8% CPU. `Vendor/dav1d/build.sh` builds `Dav1dKit.xcframework` for Apple
silicon and Intel (Intel's assembly needs `nasm`; without it that slice is plain
C). Pausing an AV1 stream stops it, and play starts again at live.

## Links

Links open in the default browser, which has the user's sign-ins. DinkDonk polls
open in a small floating window instead, so chat stays usable beside it.

Signing in on destiny.gg and connecting Glorp sync both open in the app's own
sign-in window, which shares one browser (`SignInBrowser`) for the app's run, so
signing in on destiny.gg once carries over to Glorp's page. Nothing is kept after
quitting, and signing out empties it. The Glorp window closes itself once sync
connects; closing it early stops the wait.

Settings has no button in the window: it's in the app menu and ⌘,, as on any Mac
app. "Sign in to chat" under chat still opens it.

## Left out from iPhone

Hold to send (Return sends), the camera cutout setting, the mobile data buffer
toggle (it still applies itself on a connection the Mac calls cellular), and
background app refresh for whispers: a Mac app stays running, so chat delivers
them, and unread counts go on the Dock icon.

## Checked

On an M2 running macOS 27.0.1: chat with emotes and flairs, the AngelThump AV1
stream, Apple's sample HLS stream, the Primetime screen (it was on during
testing, so Kick and Twitch embeds weren't played), Settings. Not yet tried:
signing in and posting, whispers, YouTube embeds, PiP, the trackpad swipe by hand.
