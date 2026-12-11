<p align="center">
  <img src="docs/icon.png" width="110" height="110" alt="Holm app icon">
</p>

<h1 align="center">HolyNotch</h1>

<p align="center"><strong>A Dynamic Island-style desktop notch for Windows and Linux (with an Android companion app).</strong></p>
<p align="center"><em>HolyNotch is a fork of <a href="https://github.com/ademerci/Holm">Holm</a> by ademerci (Apache License 2.0), running on its own server infrastructure with mobile sync, KLIPY GIFs, Extranet, and Ämtli support.</em></p>
<p align="center">Control playback, see what needs your attention, and share files from the top of your screen.</p>

<p align="center">
  <a href="https://github.com/Elifoxcoder/Holm/releases/latest"><img src="https://img.shields.io/badge/Download-GitHub-0969DA?style=for-the-badge&amp;logo=github" alt="Download HolyNotch on GitHub"></a>
</p>

<p align="center">
  <a href="https://github.com/Elifoxcoder/Holm/releases/latest"><img src="https://img.shields.io/github/v/release/Elifoxcoder/Holm?label=Version&amp;color=0969da" alt="Latest stable HolyNotch version"></a>
  <a href="#install"><img src="https://img.shields.io/badge/Platform-Windows_%2B_Linux_%2B_Android-256F70" alt="Platforms: Windows, Linux, and Android"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-327247" alt="Apache 2.0 License"></a>
</p>

<p align="center">
  <a href="#install">Install</a> · <a href="#features">Features</a> · <a href="CHANGELOG.md">Release notes</a>
</p>

<p align="center">
  <img src="docs/readme/media.png" width="400" alt="Holm's open notch with album art, a seek bar, and playback controls">
  <img src="docs/readme/today.png" width="400" alt="Holm's Today view with the clock, weather, a reminder, and a note">
</p>

## Install

| Platform | Requirements | How to start |
| --- | --- | --- |
| Windows | x64, Windows 10 version 2004 or later, or Windows 11 | Run `HolyNotch.exe` or extract `HolyNotch-<version>-win-x64.zip`. |
| Linux | x64, X11 or XWayland | Extract the Linux archive and run `./HolyNotch`. |
| Android | Android 8.0+ | Build or install from `mobile/` for phone notifications, TOTP sync, and Beam companion support. |

Both desktop builds are available on the [latest GitHub release](https://github.com/Elifoxcoder/Holm/releases/latest) and include the .NET runtime. Once HolyNotch is running, move your pointer over the notch at the top of your screen to open it. Right-click the notch to open Settings.

## Features

| Feature | What you can do |
| --- | --- |
| Media | Play, pause, skip, seek, and adjust volume. The notch can pick up colours from the album art. |
| Live updates | See messages, downloads, and battery or connection status at a glance. System integration varies by platform. |
| Everyday tools | Check the weather and your next reminder, jot down a note, or open clipboard history and the calculator. |
| Beam and Shelf | Drop files on the notch to send them to friends or nearby devices. Keep files on the Shelf and drag them out when you need them. |
| Customisation | Rearrange the Start page, show or hide tools, and choose a design and accent colour. |

## Holm in everyday use

- **Skip a track while you work.** The collapsed notch shows what's playing. Hover over it to open the player, skip the track, or turn the volume down, then move your pointer away to return to what you were doing.
- **Find a download as soon as it finishes.** When a browser download completes, the notch pops out with the file name. Use **Show** to jump to it in your file manager.
- **Send a file or set it aside.** Drag a PDF onto the notch and choose a nearby device in Beam. If you need the file in another window, drop it on the **Shelf** and drag it back out once that window is open.

## Screenshots

<p align="center">
  <img src="docs/readme/beam.png" width="400" alt="Beam with a file drop area and options to receive by QR code or a copied code">
  <img src="docs/readme/design.png" width="300" alt="Design settings with theme previews including Prism Glass, Frutiger Aero, and Retro 98">
  <br>
  <em>Beam sharing and the Design picker</em>
</p>

## Help and feedback

- [Open an issue](https://github.com/Elifoxcoder/Holm/issues) to report a bug or suggest a feature. For security reports, follow the [security policy](SECURITY.md).

## Contributing

Holm is built with Avalonia and .NET 10. Install the [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0), then build from the repository root.

**Windows**

```sh
dotnet build Holm.slnx -c Release
```

**Linux x64**

```sh
dotnet build Holm.App/Holm.App.csproj -c Release -r linux-x64
```

See [AGENTS.md](AGENTS.md) for the architecture, tests, and packaging workflow, and [CONTRIBUTORS.md](CONTRIBUTORS.md) for project credits.

## License

HolyNotch is a fork of [Holm](https://github.com/ademerci/Holm) by ademerci, open source under the [Apache License 2.0](LICENSE): you may use, change and share it, also commercially, as long as you keep the licence and copyright notices and say what you changed. Holm up to 2.9.0 and earlier HolyNotch releases were released under the MIT License (Copyright (c) 2026 ademerci); those releases stay under it. The AI usage rings and Claude limit reading are ported from [Codenotch](https://github.com/vinzdg/codenotch) by Vinz (MIT License).
