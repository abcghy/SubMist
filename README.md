# SubMist

English | [简体中文](README.zh-CN.md)

**Mist over the subtitles, so you listen instead of read.**

SubMist is a macOS menu bar app that blurs burned-in subtitles in any video, in any player or browser. It is made for people learning a language by watching videos whose subtitles cannot be turned off.

> **Status: early development.** There is nothing to download yet. See the [roadmap](ROADMAP.md).

## Planned features

- **Real blur, not a black bar.** The picture's colours still come through; the text does not.
- **One-key subtitle detection.** Press a shortcut and on-device OCR finds the subtitles and places the blur.
- **Stays with the video.** The blur belongs to the player window. Switch to a chat app and it does not get in the way.
- **Peek.** Hold a key to see the subtitles for a moment, release to hide them again.
- **Remembers.** Each app or website keeps its own position.
- **Native and local.** Built with system frameworks only. Nothing leaves your computer.

## Platforms

macOS 14 or later comes first. Windows and Linux may follow; the shared logic is kept free of macOS-only code for that reason. See [architecture](docs/ARCHITECTURE.md).

## Building

Needs Xcode 26 or later. Open `macOS/SubMist.xcodeproj` and run, or see [AGENTS.md](AGENTS.md) for the commands. So far, you can draw an area over any player window from the menu bar to blur it, move and resize it, and pick a style.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) (Chinese); issues and pull requests in English are welcome. Report security problems [privately](SECURITY.md).

## License

[GPL-3.0](LICENSE). You may use, change and share SubMist, including commercially, as long as any version you distribute stays open source under the same license.
