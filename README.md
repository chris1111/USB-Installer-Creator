[![pages-build-deployment](https://github.com/chris1111/USB-Installer-Creator/actions/workflows/pages/pages-build-deployment/badge.svg)](https://github.com/chris1111/USB-Installer-Creator/actions/workflows/pages/pages-build-deployment) [![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](https://github.com/chris1111/USB-Installer-Creator/blob/main/LICENSE) [![.github/workflows/release.yml](https://github.com/chris1111/USB-Installer-Creator/actions/workflows/release.yml/badge.svg)](https://github.com/chris1111/USB-Installer-Creator/actions/workflows/release.yml)

<p align="center">
  <img src="Resources/LogoIcon.png" width="180" alt="USB Installer Creator">
</p>

<h1 align="center">USB Installer Creator</h1>

<p align="center">
  Create a bootable macOS installer USB key with <b>one button</b>.<br>
  macOS Big Sur 11 to macOS Tahoe 26.
</p>

<p align="center">
  <a href="https://github.com/chris1111/USB-Installer-Creator/releases/latest"><b>Download</b></a> ·
  <a href="https://chris1111.github.io/USB-Installer-Creator/">Website</a>
</p>

<p align="center">
  <img src="Screenshot.png" width="460" alt="USB Installer Creator window">
</p>

## Features

- **One button** — choose the USB key, erase it, choose the installer, done.
- **Whole disk erase** as Mac OS Extended (Journaled), GUID Partition Map.
- **Installer picker** opens in `/Applications` and only accepts full installers (Big Sur 11 to Tahoe 26).
- **Real progress** — the percentage comes from `createinstallmedia` itself, with the current step shown below the bar.
- **Safe disk list** — only external physical disks are offered; the disk running macOS is never listed.
- **Clean finish** — the `Shared Support` disk images left mounted by `createinstallmedia` are ejected, so the same USB key can be erased again right away.
- **Save Log** — *File > Save Log…* (⌘S) saves the full session log as a `.txt` file on the Desktop.
- **27 languages** — the app follows the macOS system language.

## Supported installers

| macOS | Version |
|---|---|
| Big Sur | 11 |
| Monterey | 12 |
| Ventura | 13 |
| Sonoma | 14 |
| Sequoia | 15 |
| Tahoe | 26 |

The installer must be the full **Install macOS ….app** (it contains `Contents/SharedSupport/SharedSupport.dmg`). Catalina and older installers are not supported.

## Requirements

- macOS 11 Big Sur or later
- An administrator password (`createinstallmedia` runs as root)
- A USB key of **32 GB or more** (the Tahoe installer is about 18 GB)

## How it works

1. Click **Create USB Installer…**
2. Choose the USB key in the list and confirm the erase.
   The whole disk is erased: `diskutil eraseDisk JHFS+ USB GPT /dev/diskN`
3. Choose the macOS installer (the window opens in `/Applications`).
4. Enter your administrator password.
   `createinstallmedia --volume /Volumes/USB --nointeraction` runs, the bar shows the progress.
5. When it is done, the USB key is named **Install macOS …** and is ready to boot.

> ⚠️ **All data on the chosen USB disk is erased.** Check the disk name and size before confirming.

## Languages

Arabic, Chinese (Simplified), Chinese (Traditional), Czech, Danish, Dutch, English, French, French (Canada), German, Greek, Hebrew, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese (Brazil), Portuguese (Portugal), Russian, Spanish, Swedish, Thai, Turkish, Ukrainian, Vietnamese.

## Building Requirements

- macOS 11 Big Sur or later
- Xcode Command Line Tools 12.2 or later (macOS 11 SDK, Swift 5.3+) — install with `xcode-select --install`
- No Xcode project and no Homebrew needed: `swiftc`, `lipo`, `codesign` and `plutil` come with macOS and the Command Line Tools

## Build

Double-click **`build.tool`**. It checks the localizations, builds a universal app (x86_64 + arm64, macOS 11+), signs it ad-hoc and opens the `build` folder with **USB Installer Creator.app**.

## Credits

Copyright © 2026 chris1111, All Rights Reserved.
