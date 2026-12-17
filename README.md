<p align="center">
  <img src="docs/images/icon.png" width="112" height="112" alt="Pairfoil app icon" />
</p>

<h1 align="center">Pairfoil</h1>

<p align="center">
  <strong>Use your Android phone with your Mac.</strong><br />
  Notifications, texts, photos, files and the clipboard, in a small native Mac app.
</p>

<p align="center">
  <a href="https://github.com/harshmandan/pairfoil/releases/latest"><img src="https://img.shields.io/github/v/release/harshmandan/pairfoil?style=flat-square&color=1d1d1f&label=download" alt="Latest release" /></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black?style=flat-square" alt="macOS 15 or later" />
  <img src="https://img.shields.io/badge/license-GPL--2.0-black?style=flat-square" alt="GPL-2.0" />
</p>

<p align="center">
  <img src="docs/images/overview.png" alt="Pairfoil's window, menu bar menu and badged app icon" />
</p>

Pairfoil is a native macOS app for **KDE Connect**, the free Android app. Pair your phone once, and it shows in the menu bar whenever it's near your Mac. It's written in Swift and SwiftUI, with no Qt, Electron or third-party libraries. There's no Pairfoil app on the phone.

## What it does

| | |
| --- | --- |
| Menu bar | Choose the menu in Settings: glass cards like Notification Center, or a classic menu bar menu. Battery and signal as separate stats or as one ring. Drop files on the icon to send them |
| Notifications | The phone's notifications as Mac banners and in the menu, grouped by app. Reply inline, use the phone's own actions, dismiss on both sides, copy one-time codes in one click |
| Messages | Read texts with their photos, and reply or start new ones from the Mac or right from the menu. Contact names and both SIMs |
| Files | Send files both ways, from the window or the menu bar icon, and browse the phone in Finder as a drive |
| Photos | The phone's newest photos in the menu, and a Photos page with all of them: albums for the folders you choose, newest first, each at its own shape. Quick Look, and a large view that opens out of the grid. Copy, save, open or drag them out. Off until you turn it on |
| Clipboard | Copy on one, paste on the other. Password-manager copies stay on the Mac |
| Media | The phone's music in the Mac's Now Playing, and the Mac's music on the phone |
| Calls | A call card on the Mac, and media pauses while you talk |
| Remote input | Use the phone as a touchpad, keyboard or presentation remote |
| Phone status | Battery, signal and network in the menu and the sidebar. Ring the phone to find it |
| Commands | Run Mac commands and Shortcuts from the phone |
| Away | Lock the Mac when the phone leaves, and connect over Tailscale when you're not on the same Wi-Fi |

## Features

<p align="center">
  <img src="docs/images/features.png" alt="Pairfoil's features: Messages, the menu bar count, notifications, the Dock badge, the phone in Finder, size, privacy and the KDE Connect plugins it supports" />
</p>

## Install

1. Download the disk image for your Mac from the **[Releases page](https://github.com/harshmandan/pairfoil/releases/latest)**: `AppleSilicon` for M1 and later, `Intel` otherwise. Pairfoil needs **macOS 15** or later.
2. Move **Pairfoil** into **Applications** and open it.
3. On your phone, install **KDE Connect** from [Google Play](https://play.google.com/store/apps/details?id=org.kde.kdeconnect_tp) or [F-Droid](https://f-droid.org/packages/org.kde.kdeconnect_tp/), select your Mac, and click **Pair** on the Mac.

Pairfoil isn't notarized, because that needs a paid Apple developer account. The first time, macOS blocks it: open **System Settings › Privacy & Security** and click **Open Anyway**, or run `xattr -cr /Applications/Pairfoil.app`.

Pairfoil updates itself, and every update must carry the same signature as the app you have ([docs/signing.md](docs/signing.md)). To use it away from your Wi-Fi, turn on **Settings › Network › Tailscale**.

## Build from source

You need **Xcode 27** or later. There are no package dependencies.

```bash
git clone https://github.com/harshmandan/pairfoil.git
cd pairfoil
xcodebuild test -project Pairfoil.xcodeproj -scheme Pairfoil -destination "platform=macOS"
```

`scripts/release.sh` builds the signed disk images; see [docs/signing.md](docs/signing.md).

The source is laid out like KDE Connect's; [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains where things live.

## License

GPL-2.0, as KDE Connect is. See [LICENSE](LICENSE). Pairfoil is an independent project and isn't part of KDE.

## Acknowledgements

- Based on [Tether](https://github.com/subhashhhhhh/Tether) by [Subhash](https://github.com/subhashhhhhh).
- Speaks the [KDE Connect](https://kdeconnect.kde.org) protocol. Its source is tracked in `Vendor/kdeconnect-kde`.
- Includes ported work from [Renato Pires](https://github.com/repires) and [youp211](https://github.com/youp211).
- Includes [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) by Jonas van den Berg (BSD-3-Clause).
