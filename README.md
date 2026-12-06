# DGG: Destiny.gg on the Mac

An unofficial fan project, not affiliated with destiny.gg. Still in development, with no builds to install yet. For iPhone, see [dgg-ios](https://github.com/murdrd00/dgg-ios); for Apple TV, [DGGTV](https://github.com/murdrd00/dgg-tv).

![Watching a stream with chat, a pin and a poll beside it](docs/watching.png)

## Signing In

Settings (⌘,) signs in on destiny.gg's own page, or takes a Login Key from Profile, then Developer. Either stays in the Mac's Keychain and is only sent to destiny.gg.

## Development

Shared code is in the `DGGKit` package under `Sources`, and the app is in `App/DGG`. Run `xcodegen` after adding app files. It started as a copy of the iPhone app, with the TV app's AV1 player, and they now change separately. [NOTES.md](NOTES.md) has the longer story.
