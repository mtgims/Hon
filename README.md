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
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#building-from-source">Building</a> ·
  <a href="#contributing">Contributing</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-library.png" alt="Hon's Library in the desktop layout: a grid of series covers with unread counts, and categories in the sidebar" width="880">
</p>

---

Hon reads manga, comics and image galleries, and keeps your library as ordinary files on your own disk. It ships with no built-in sources: it reads the folders and CBZ archives you already have, and sites come as extensions you choose to install. It speaks English and Spanish. It is built on three rules:

- **You decide what is filtered.** The app ships with no blacklist, no hidden filter and no remote list. You see everything, minus the rules you write yourself, and every rule can be edited or switched off.
- **Everything can be customized.** Every setting is searchable, can be reset on its own, and is included when you export your configuration.
- **Your data stays local.** Downloads are plain folders or CBZ archives with a readable `info.json`. There is no telemetry, no Hon account and no server.

## Install

Downloads are on the [Releases](https://github.com/mtgims/hon/releases) page. What changed in each version is in the [changelog](CHANGELOG.md), which the app also shows under Settings › About.

### Android

Requires Android 7.0 or later. Download one APK:

| File | For |
|---|---|
| `hon-android-arm64-v8a.apk` | Almost every phone from the last several years |
| `hon-android-armeabi-v7a.apk` | Older 32-bit phones |
| `hon-android-x86_64.apk` | Chromebooks and emulators |

Allow your browser or file manager to install apps when Android asks. The app updates itself (see [Updates](#updates)); [Obtainium](https://github.com/ImranR98/Obtainium) works too, if you prefer it.

### Linux

Two downloads with the same app:

- **AppImage** (`hon-linux-x64.AppImage`): one file. Make it executable and run it:

  ```sh
  chmod +x hon-linux-x64.AppImage
  ./hon-linux-x64.AppImage
  ```

- **Tarball** (`hon-linux-x64.tar.gz`): a folder.

  ```sh
  tar -xzf hon-linux-x64.tar.gz
  ./hon/hon
  ```

Keep the AppImage or the `hon` folder somewhere you can write to (for example `~/Applications`), so the app can update itself.

Needs GTK 3. Logins are stored in your desktop's keyring (GNOME Keyring, KWallet or another Secret Service). Without one, the app still works, but logins last only until you close it.

On Wayland with an NVIDIA card, the app runs through XWayland by default. If the window flickers, try another option in Settings › Appearance › Linux display mode.

### Windows

Windows 10 or 11, 64-bit. Two downloads with the same app:

- **Installer** (`hon-windows-x64-setup.exe`): installs for your user only, without administrator rights, with a Start menu entry and an uninstaller. Settings stay in `%APPDATA%\Hon`, the library in `Documents\Hon`.
- **Portable** (`hon-windows-x64.zip`): unzip anywhere you can write to, even a USB drive, and run `Hon\hon.exe`. Settings, cache and library stay in `Hon\userdata`, so the whole folder moves together.

The files aren't signed with a paid certificate, so Windows SmartScreen may warn the first time: choose *More info*, then *Run anyway*. Logins are stored in Windows Credential Manager, on this computer only.

### iOS

`hon-ios.ipa` is unsigned: install it with a sideloading tool such as [AltStore](https://altstore.io), [SideStore](https://sidestore.io) or [Sideloadly](https://sideloadly.io), which sign it with your own Apple ID. Your library shows up in the Files app under *On My iPhone › Hon*. iOS doesn't let a sideloaded app replace itself, so Hon tells you when a new version is out and you install it the same way.

### Other platforms

A macOS project is included, but it has not been built or tested yet. Reports and fixes are welcome.

### Verifying a download

Each release includes a `SHA256SUMS` file:

```sh
sha256sum -c SHA256SUMS --ignore-missing
```

Every APK is signed with the same key (`CN=Hon`), whose SHA-256 certificate fingerprint is

```
6d:5d:ee:1e:0c:0a:ee:a6:8f:28:57:c0:42:59:23:8a:a9:31:8f:3b:ca:a2:41:5f:e4:7e:9b:e3:e6:71:4f:65
```

Check it with `apksigner verify --print-certs <file>.apk` or `keytool -printcert -jarfile <file>.apk`. Android also refuses an update signed with a different key.

### Updates

Every download except iOS looks for a new version once a day and installs it by itself. Settings › Hon updates changes that: install automatically, ask first, only tell you, or never check, and how often to look.

- **Linux:** the new version is downloaded in the background and replaces the `hon` folder when you close the app (or right away with *Restart now*). The previous version is kept next to it as `.hon.previous`: to go back, close the app and rename that folder to `hon`.
- **AppImage:** the new file replaces the old one right away and runs from the next start. The old one is kept as `.hon-linux-x64.AppImage.previous` (or whatever you named it); rename it back to go back.
- **Windows:** the installer version runs the new installer silently when you close the app. The portable version replaces its folder when you close the app, keeps `userdata`, and leaves the previous version next to it as a hidden `.Hon.previous` folder.
- **iOS:** you are told about a new version, with a link to the download.
- **Android:** the update is installed when you leave the app. The first time, Android asks you to allow Hon to install apps; from Android 12 on, later updates need no confirmation. Downloads wait for Wi-Fi unless you allow mobile data.

Every release is described by `update.json`, signed with the developers' Ed25519 key, and the app installs nothing that doesn't match that signature. Updates come from this repository's releases by default. If it ever moves, point Settings › Hon updates › Update address at a mirror: a mirror can serve the files but cannot change them. The update check asks only for that one file; nothing about you or your library is sent. Builds made from source don't update themselves.

## Features

| Area | What you can do |
|---|---|
| **Library** | Reads folders of images and CBZ archives, with a readable `info.json` for titles and tags. Sort it into categories, search it, and pick up where you left off. Series show their unread chapters, Updates lists new chapters as they come out, and History lists what you read by day |
| **Series** | Every chapter in one list, filtered by language and scanlation group, with one copy of each chapter by default and the chapter numbers missing from the list marked. Download a series, only its new chapters, or a few chosen ones |
| **Blacklists** | Match tags, titles, uploaders, categories, languages, artists, groups, parodies, characters, page counts, ratings, favorite counts or single galleries. Exact text, contains, wildcard or regular expression. Hide, blur, dim or always allow. Separate lists, each applied where you choose. Import and export as text or JSON, or import the blacklist of your account on a site. What a site's account blacklist marks is shown unless you choose to hide, blur or dim it |
| **Search** | A builder for included and excluded tags, sort and page range, with tag suggestions, or type the site's own search syntax. Each site's own options (rating, categories and so on) are filters you can set per search, with defaults you choose. Text added to every search on a site, a default site, recent searches, saved searches, and Home tabs built from any search |
| **Favorites** | Browse your favorites on the sites you're signed in to, by folder where the site has them. Add and remove them from the gallery page or a cover's menu, download a folder at once, or download new favorites when the app starts |
| **Reader** | Left to right, right to left, vertical and continuous scrolling. Manhwa, webtoons and other long strips open in continuous scroll by themselves, and you can pick a mode per series. Two-page spreads, fit modes with pinch and double-tap zoom in all of them, thin strips joined to their page, configurable tap zones, keyboard shortcuts, background color, preloading and auto-advance. It opens at once and loads the chapter inside |
| **Interface** | A desktop layout with a sidebar, context menus and rebindable shortcuts, and a touch layout with bottom bars, sheets and gestures. On touch, a Material style, or an iOS style drawn after Apple's own apps: a floating tab bar and buttons of frosted glass, grouped lists, inset sheets, and a reader whose controls float over the page. Theme, accent color, text size, app size, grid layout, badges and the order of every section |
| **Languages** | English and Spanish, for Latin America and for Spain. Hon asks on first start; Settings › Appearance › Language changes it or follows the system |
| **Extensions** | Add sites from repos you choose, or from a file (Settings › Extensions). They bring search, Home tabs, downloads, favorites and account features, and your search filters, saved searches and blacklists work the same with all of them. Sign in on the site's own page inside Hon (in a window of its own on Linux and Windows), paste your cookies, or enter an API key. Each extension runs in a sandbox, and its sign-in is only ever sent to the sites it declares. Repos are signed, and Hon only accepts updates from the key you trusted. A repo's page installs, updates or removes everything in a language at once, and an “Add to Hon” link (`hon://add-repo?url=…`) adds a repo in one tap. When a gallery is missing from one site but its mirror has it, Hon offers to open it there |

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/desktop-blacklist.png" alt="Filters: rules you wrote, grouped into lists"></td>
    <td width="50%"><img src="docs/screenshots/desktop-settings.png" alt="Appearance settings in the light theme with a blue accent"></td>
  </tr>
  <tr>
    <td align="center">Filters you write yourself, in as many lists as you like</td>
    <td align="center">Light or dark theme, any accent color</td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/desktop-reader.png" alt="Reader showing two pages side by side, right to left"></td>
    <td width="50%"><img src="docs/screenshots/desktop-gallery.png" alt="A series page with its chapters, and the chapters missing from it marked"></td>
  </tr>
  <tr>
    <td align="center">Reader with two-page spreads</td>
    <td align="center">Every chapter of a series, and which ones are missing</td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/phone-library.png" alt="Library in the touch layout" width="27%">&nbsp;
  <img src="docs/screenshots/phone-gallery.png" alt="A series page in the touch layout" width="27%">&nbsp;
  <img src="docs/screenshots/phone-reader.png" alt="A long-strip title in continuous scroll, with the reader's controls shown" width="27%">
</p>

<p align="center"><sub>The touch layout, as on a phone, in the Material style…</sub></p>

<p align="center">
  <img src="docs/screenshots/ios-library.png" alt="Library in the iOS style: the large title beside a glass capsule of buttons, and a floating tab bar" width="27%">&nbsp;
  <img src="docs/screenshots/ios-gallery.png" alt="A series page in the iOS style: Read as a capsule, its other buttons in one glass capsule over the chapters" width="27%">&nbsp;
  <img src="docs/screenshots/ios-reader.png" alt="The reader in the iOS style, its controls floating over the page as glass islands" width="27%">
</p>

<p align="center"><sub>…and in the iOS style (Settings › Appearance › Style). All screenshots use generated placeholder titles.</sub></p>

## Usage

### Desktop

Settings › Appearance › Interface switches between the desktop and touch layouts. Every shortcut can be changed in Settings › Shortcuts.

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
| <kbd>Ctrl</kbd>+click, <kbd>Shift</kbd>+click, <kbd>Ctrl</kbd>+<kbd>A</kbd> | Select several galleries |
| <kbd>Ctrl</kbd>+wheel | Resize covers, or zoom in the reader |
| <kbd>F</kbd> | Full screen in the reader |

</details>

### Touch

- Long-press a cover for its actions, or to select several (Settings › Gallery grid).
- Long-press a Home tab to edit, move or remove it. Tap the current section again to jump to the top.
- Settings › Appearance › Style picks the Material or the iOS look on any phone or tablet; Automatic follows the device.
- In the reader, tap the sides to turn pages (as fast as you like) and the middle for the menu. Double-tap or pinch to zoom, in any page fit. Volume-button paging, rotation lock and keeping the screen on are in the reader's settings.

### Blacklist text format

Blacklists can be imported and exported as plain text, one rule per line:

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

## Privacy

Without extensions, the only address Hon contacts is the update address in Settings › Hon updates (GitHub by default). Extensions contact the sites they are for, and the repos you added are checked when you ask for updates.

- Logins live in your system's keyring. They are never written to settings, exports or logs, and are only sent over HTTPS to their own site. Extensions never see them: they get stand-ins that Hon replaces only in requests to the sites the extension declares.
- Settings exports exclude logins and proxy passwords.
- The update check downloads `update.json` and nothing else; turn it off in Settings › Hon updates.
- Nothing is collected or sent anywhere else.

## Building from source

Requires Flutter 3.50 or later, and JDK 21 for Android.

```sh
flutter pub get
flutter run -d linux                            # or a device id
flutter build linux --release
flutter build apk --release --split-per-abi
```

Release builds are signed with the key described by the `key.properties` file at `$HON_KEY_PROPERTIES`, or `~/.config/hon/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). Without one, they fall back to the debug key.

To produce the files for a release, use `tool/build_release.sh`. It builds from a clean copy of a commit, refuses debug-signed APKs and versions without a changelog entry, and writes everything to `dist/<version>/` with release notes and checksums.

## Contributing

Bug reports and fixes are welcome.

- **Setup:** run `git config core.hooksPath .githooks`. The hooks stop commits that contain keys or passwords.
- **Tests:** `flutter analyze` and `flutter test` must pass.
- **Settings:** a new behavior that someone might reasonably want differently gets an option in `lib/core/settings.dart`. It then becomes searchable, resettable and exportable automatically.
- **Filtering:** the app must never hide anything on its own. Only rules and filters the user created or turned on may hide, blur or dim content.
- **Changelog and versions:** add a line under `## [Unreleased]` in [`CHANGELOG.md`](CHANGELOG.md), written for the people who use the app. It follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/); the comment at the top of that file explains both, including what counts as a breaking change.
- **Translations:** every text the app shows goes through `tr()` or `plural()` in [`lib/core/l10n.dart`](lib/core/l10n.dart), with the English as its key. The Spanish is in [`lib/l10n/es.dart`](lib/l10n/es.dart) (Spain's is derived from Latin America's, with its own words where they differ), and `test/l10n_test.dart` fails if a text has no translation or one drops a `{placeholder}`. Translations should read like an app written in that language, not word for word. New languages are welcome.
- **Extensions:** sites are JavaScript extensions; see [`docs/EXTENSIONS.md`](docs/EXTENSIONS.md) for the protocol and [`extension-template/`](extension-template/) to start one. They never go in this repository.
- **Logo and icons:** every icon file is generated from one drawing in `tool/icons.py`. Change it there and run `python3 tool/icons.py`; don't edit the generated files.

<details>
<summary>Changelog commands</summary>

```sh
dart run tool/changelog.dart check            # report mistakes
dart run tool/changelog.dart release 1.2.0    # turn Unreleased into 1.2.0, update the links, bump pubspec.yaml
dart run tool/changelog.dart tag              # after committing it: tag the release v1.2.0
dart run tool/changelog.dart notes 1.2.0      # print release notes as Markdown
```

</details>

## Disclaimer

Hon is an independent project. It hosts no content and ships with no sources: it shows the files you add and what the sites you choose through extensions serve. You are responsible for following the laws where you live and the terms of the sites you use.

## License

Copyright © 2026 Hon contributors

Hon is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but without any warranty. See [LICENSE](LICENSE) for details.
