# SubMist

English | [简体中文](README.zh-CN.md)

**Listen first. Peek when you need a word.**

SubMist is a macOS menu bar app that helps you practise listening with videos that have burned-in subtitles. Draw a box over the subtitles to blur them, then hold a shortcut to read a line you missed. The blur follows the player window and leaves the video file untouched.

[Installation](#install-and-open-submist) · [Build from source](#building) · [Roadmap](ROADMAP.md)

## Try it without granting permissions

1. Open a video and wait for a subtitle to appear.
2. Choose **Draw Area to Blur…** from the SubMist menu and drag a rectangle over the subtitles. Press Esc to cancel.
3. Hold **⌥⇧Space** to read the subtitles. Release the keys to blur them again.

Hover over the blur to adjust its position, size or style. SubMist remembers the position and style for each app.

| Action | Default shortcut |
| --- | --- |
| Draw a blur area | ⌥⇧D |
| Toggle blur | ⌥⇧B |
| Peek | Hold ⌥⇧Space |
| Detect subtitles | ⌥⇧S |

You can change these shortcuts in Settings. ⌥ means Option and ⇧ means Shift.

## Optional features and privacy

- **Detect subtitles.** Press ⌥⇧S while subtitles are visible. With Screen Recording permission, SubMist samples a few frames from the player and locates the text on your Mac. If it detects bilingual subtitles, you can choose which language to blur. SubMist doesn’t save or upload the frames.
- **Remember settings by website.** In Safari and Chromium-based browsers, allow Automation access and draw a new area on each site. SubMist uses just the domain to identify the site. Without access, settings still work per app.

## Install and open SubMist

1. Download the universal `.dmg` or `.zip` from [GitHub Releases](https://github.com/abcghy/SubMist/releases). Both work on Apple silicon and Intel Macs running macOS 14 or later. If no packages are listed yet, see [Building](#building).
2. Open the disk image and drag SubMist onto Applications, then eject the image. For the ZIP, double-click it and move SubMist to Applications.
3. Open SubMist from Applications. We use a free ad hoc signature without a paid Apple Developer membership, so Apple has not notarized the app. Gatekeeper normally blocks the first launch.
4. If macOS says it cannot verify the developer or check for malware, dismiss the alert. Only if you trust the download, go to **System Settings → Privacy & Security**, scroll down to SubMist, click **Open Anyway**, then confirm **Open**. Look for SubMist in the menu bar. See [Apple’s instructions](https://support.apple.com/en-us/102445).

Alternatively, if you trust the copy you installed from GitHub Releases, you can remove its download quarantine flag in Terminal and open SubMist again.

```sh
xattr -dr com.apple.quarantine /Applications/SubMist.app
```

To update, quit SubMist and replace it in Applications. If you previously granted Screen Recording or Automation access and it stops working, toggle the relevant permission off and on in Privacy & Security, then reopen SubMist. Drawing a blur manually requires no permissions.

## Building

Needs Xcode 26 or later. Open `macOS/SubMist.xcodeproj` and run, or see [AGENTS.md](AGENTS.md) for the commands.

See the [architecture guide](docs/ARCHITECTURE.md) for a tour of the code.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) (Chinese); issues and pull requests in English are welcome. Report security problems [privately](SECURITY.md).

## License

[GPL-3.0](LICENSE). You may use, change and share SubMist, including commercially, as long as any version you distribute stays open source under the same license.
