<p align="center">
  <img src="docs/logo/icon.svg" width="112" height="112" alt="Hon logo: an open book with a ribbon marking the page">
</p>

<h1 align="center">Hon</h1>

<p align="center">
  A reader for your manga and comics library that leaves every choice to you.
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: GPL-3.0-or-later" src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue"></a>
  <img alt="Platforms: Android, Linux, Windows, iOS" src="https://img.shields.io/badge/platforms-Android%20%7C%20Linux%20%7C%20Windows%20%7C%20iOS-informational">
  <img alt="Built with Flutter" src="https://img.shields.io/badge/built%20with-Flutter-02569B">
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#install">Install</a> ·
  <a href="#tips">Tips</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#contributing">Contributing</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-library.webp" alt="Hon's Library in the desktop layout: a grid of covers, the picked series beside it with a button to continue and its chapters, and categories in the sidebar" width="880">
</p>

---

Hon reads the manga, comics and image galleries on your disk, and the sites you add as extensions. It comes with no sites of its own.

- **You decide what is filtered.** No built-in blacklist, no hidden filter.
- **Everything can be customized.** Every setting can be searched, reset and exported.
- **Your library is yours.** Plain folders and CBZ files on your disk. No account, no telemetry.

## Features

- **Best versions.** Search all your sources at once, and see which one has the best copy of each title.
- **Migrate library.** Move one title, or your whole library, to better copies. Your reading progress comes along.
- **Catalogue.** Find something new among trending, top rated and just updated titles.
- **Your own files.** Import CBZ and ZIP archives or folders of images, `ComicInfo.xml` included.
- **Reader.** Single pages, two-page spreads or continuous scroll, running from one chapter into the next. Webtoons open the right way by themselves.
- **Library.** Categories, unread counts, new chapters as they come out, and missing chapters marked.
- **Sync.** Link your phone, tablet and computer by scanning a code. Your library, reading progress, filters, searches and extensions stay the same on all of them.
- **Downloads.** A whole series, only the new chapters, or just the ones you pick.
- **Filters.** Hide, blur or dim by tag, title, artist, language and more.
- **Extensions.** Add sites from the repos you choose. Each one runs in a sandbox and never sees your sign-in.
- **At home on every device.** A desktop layout with shortcuts, and a touch layout in Material or iOS style. In English and Spanish.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/desktop-blacklist.webp" alt="Filters: rules you wrote, grouped into lists"></td>
    <td width="50%"><img src="docs/screenshots/desktop-settings.webp" alt="Appearance settings in the light theme with a blue accent"></td>
  </tr>
  <tr>
    <td align="center">Filters you write yourself, in as many lists as you like</td>
    <td align="center">Light or dark theme, any accent color</td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/desktop-reader.webp" alt="Reader showing two pages of Pepper&amp;Carrot side by side"></td>
    <td width="50%"><img src="docs/screenshots/desktop-gallery.webp" alt="A series page, its chapters beside the cover and the chapters missing from it marked"></td>
  </tr>
  <tr>
    <td align="center">Reader with two-page spreads</td>
    <td align="center">Every chapter of a series, and which ones are missing</td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/phone-library.webp" alt="Library in the touch layout: a large cover of the series being read, above the grid of all covers" width="27%">&nbsp;
  <img src="docs/screenshots/phone-gallery.webp" alt="A series page in the touch layout" width="27%">&nbsp;
  <img src="docs/screenshots/phone-reader.webp" alt="A comic in continuous scroll, with the reader's controls shown" width="27%">
</p>

<p align="center"><sub>The touch layout, as on a phone, in the Material style…</sub></p>

<p align="center">
  <img src="docs/screenshots/ios-library.webp" alt="Library in the iOS style: the categories beside a glass capsule of buttons, and a floating tab bar" width="27%">&nbsp;
  <img src="docs/screenshots/ios-gallery.webp" alt="A series page in the iOS style: Continue as a capsule beside a glass capsule with its other buttons" width="27%">&nbsp;
  <img src="docs/screenshots/ios-reader.webp" alt="The reader in the iOS style, its controls floating over the page as glass islands" width="27%">
</p>

<p align="center"><sub>…and in the iOS style (Settings › Appearance › Style). The reader shows <a href="https://www.peppercarrot.com">Pepper&amp;Carrot</a> by David Revoy, <a href="https://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a>. Covers belong to their owners and are only examples: Hon comes with no titles.</sub></p>

## Install

Get the latest version from [Releases](https://github.com/mtgims/hon/releases).

| System | Download | Good to know |
|---|---|---|
| **Android** 7.0+ | `hon-android-arm64-v8a.apk` | For almost every phone. Older 32-bit phones: `armeabi-v7a`. Chromebooks and emulators: `x86_64` |
| **Windows** 10, 11 | `hon-windows-x64-setup.exe` | No administrator rights needed. Portable version: `hon-windows-x64.zip` |
| **Linux** | `hon-linux-x64.AppImage` | Make it executable and run it. As a folder: `hon-linux-x64.tar.gz` |
| **iOS** | `hon-ios.ipa` | Install it with [AltStore](https://altstore.io), [SideStore](https://sidestore.io) or [Sideloadly](https://sideloadly.io) |

Hon tells you about new versions and installs them when you say so, or by itself if you prefer (Settings › Hon updates). On iOS you install them the same way as the first time.

<details>
<summary>Windows: the SmartScreen warning, and where files are kept</summary>

The files aren't signed with a paid certificate, so SmartScreen may warn the first time: choose *More info*, then *Run anyway*.

The installed version keeps settings in `%APPDATA%\Hon` and the library in `Documents\Hon`. The portable one keeps everything in `Hon\userdata`, so the whole folder can move, even on a USB drive.

</details>

<details>
<summary>Linux: requirements, sign-ins and flicker</summary>

- Needs GTK 3.
- Keep the AppImage or the `hon` folder somewhere you can write to, such as `~/Applications`, so Hon can update itself.
- Sign-ins are kept in your desktop's keyring (GNOME Keyring, KWallet or another Secret Service). Without one, they last until you close Hon.
- If the window flickers with an NVIDIA card on Wayland, try another option in Settings › Appearance › Linux display mode.

</details>

<details>
<summary>How updates work, and going back to the previous version</summary>

Hon looks for a new version once a day. One you agreed to is installed when you close or leave the app; an AppImage is replaced right away and runs from the next start. On Android, downloads wait for Wi-Fi unless you allow mobile data.

Every update is signed, and Hon refuses one that doesn't match the signature, whichever address serves it. Builds made from source don't update themselves.

The previous version is kept beside the new one. To go back, close Hon and rename it to the original name:

- **AppImage:** `.hon-linux-x64.AppImage.previous`
- **Linux folder:** `.hon.previous`
- **Windows portable:** `.Hon.previous` (a hidden folder)

</details>

<details>
<summary>Verifying a download</summary>

Each release includes a `SHA256SUMS` file:

```sh
sha256sum -c SHA256SUMS --ignore-missing
```

Every APK is signed with the same key (`CN=Hon`), whose SHA-256 certificate fingerprint is

```
6d:5d:ee:1e:0c:0a:ee:a6:8f:28:57:c0:42:59:23:8a:a9:31:8f:3b:ca:a2:41:5f:e4:7e:9b:e3:e6:71:4f:65
```

Check it with `apksigner verify --print-certs <file>.apk` or `keytool -printcert -jarfile <file>.apk`. Android also refuses an update signed with a different key.

</details>

## Tips

- **Touch:** hold a cover for its actions. Hold a tab in Browse to edit, move or remove it.
- **Reader:** tap the sides to turn pages and the middle for the menu. Double-tap or pinch to zoom.
- **Desktop:** <kbd>Ctrl</kbd>+<kbd>K</kbd> searches. Every shortcut can be changed in Settings › Shortcuts.

<details>
<summary>Default shortcuts</summary>

| Keys | Action |
|---|---|
| <kbd>Ctrl</kbd>+<kbd>K</kbd> | Search |
| <kbd>Ctrl</kbd>+<kbd>1</kbd> … <kbd>Ctrl</kbd>+<kbd>9</kbd> | Go to a section, in sidebar order |
| <kbd>Alt</kbd>+<kbd>←</kbd>, mouse back button | Back |
| <kbd>Ctrl</kbd>+<kbd>,</kbd> | Settings |
| <kbd>Ctrl</kbd>+<kbd>B</kbd> | Collapse the sidebar |
| <kbd>F5</kbd> | Refresh |
| <kbd>Ctrl</kbd>+click, <kbd>Shift</kbd>+click, <kbd>Ctrl</kbd>+<kbd>A</kbd> | Select several titles |
| <kbd>Ctrl</kbd>+wheel | Resize covers, or zoom in the reader |
| <kbd>F</kbd> | Full screen in the reader |

</details>

<details>
<summary>Filters as text, to import or export</summary>

One rule per line:

| Syntax | Meaning |
|---|---|
| `some tag` | Hide galleries with this tag |
| `field=value` | Match another field: title, artist, group, parody, character, language, category, uploader, pages, rating, favorites or id. Titles match on any part |
| `/regex/` | Regular expression |
| `*` | Wildcard |
| `!` prefix | Always allow, even if another rule matches |
| `~` prefix | Blur instead of hiding |
| `?` prefix | Dim instead of hiding |
| `#` prefix | Comment |

```
# Example
some tag
artist=someone
~title=preview
!group=favorite circle
```

</details>

## Privacy

Nothing about you or your library is collected. Hon only contacts:

- **the update address**, GitHub by default, for new versions (Settings › Hon updates);
- **[MangaBaka](https://mangabaka.org) and [MangaUpdates](https://www.mangaupdates.com)**, for the catalogue (Settings › Browse › Catalogue turns it off). Hon also looks titles up on MangaBaka by name for a sharper large cover when their source only has a small one (Settings › Title page › Large cover pictures);
- **the sites and repos of the extensions you add;**
- **public [Nostr](https://nostr.com) relays, only if you link devices** (Settings › Sync, where you can change them). Your library, reading progress, filters, searches and which extensions you have go through them encrypted; sign-ins never do. A relay sees your internet address, when something is sent and roughly how much;
- **your own devices on the same network, only if you link them.** They talk directly and encrypted. To find each other, Hon tries the addresses of your home network while you link a device or open Settings › Sync, and at most once an hour while no relay works. Settings › Sync › Sync through picks Wi-Fi, relays or both.

Sign-ins stay in your system's keyring, never in settings, exports or logs, and are only sent over HTTPS to their own site. Extensions never see them.

The camera is only used to scan the code that links two devices. Pictures are read on the device and never saved or sent.

## Contributing

Bug reports, fixes, translations and ideas are welcome: start with [CONTRIBUTING.md](CONTRIBUTING.md). Sites are [extensions](docs/EXTENSIONS.md), so problems with one go to [hon-extensions](https://github.com/mtgims/hon-extensions) or the repo it came from. Security problems are reported privately, as [SECURITY.md](SECURITY.md) explains, and everyone follows the [code of conduct](CODE_OF_CONDUCT.md).

## Thanks

Hon's own extensions owe a lot to the maintainers and contributors of [Keiyoushi's extensions-source](https://github.com/keiyoushi/extensions-source) for Mihon. The [hon-extensions README](https://github.com/mtgims/hon-extensions#thanks) says what comes from where.

## Disclaimer

Hon is an independent project. It hosts no content and ships with no sources: it shows the files you add and what the sites you choose through extensions serve. You are responsible for following the laws where you live and the terms of the sites you use.

## License

Copyright © 2026 Hon contributors

Hon is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but without any warranty. See [LICENSE](LICENSE) for details.
