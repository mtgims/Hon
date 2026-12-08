# Changelog

What changed in each version of Hon, newest first. The app shows this list in Settings › About, and once after each update.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Hon uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!--
How to write an entry (the app and the tests read this file, so keep the shape):

- Add your change under "## [Unreleased]", in the section that fits:
    ### Added       something new
    ### Changed     something works or looks different
    ### Fixed       a bug is gone
    ### Removed     something is gone
    ### Deprecated  something will go away in a later version
    ### Security    a security fix
    ### Internal    only matters to developers (hidden in the app unless the user turns it on;
                    Hon's own addition to Keep a Changelog's six)

- One "- " line per change. Write it for someone who uses the app, not for
  someone who reads the code: say what they will notice, and where.
    Good: "- Settings › Reader: choose how far a tap turns the page."
    Bad:  "- Refactor tap handling in reader_screen.dart."
- Mention the setting or screen by its name in the app (Settings › Section › Name).
- `code`, **bold** and [links](https://example.org) are fine. No nested lists.
- Don't add a version yourself. To release, run:
    dart run tool/changelog.dart release 1.2.0
  It moves Unreleased under "## [1.2.0] - <today>", updates the comparison links at the
  bottom and bumps pubspec.yaml. Commit, then "dart run tool/changelog.dart tag" tags it v1.2.0.

Versions (semver.org): MAJOR.MINOR.PATCH. What Hon promises to keep working, its public API:
the library on disk (folders, CBZ, info.json), the extension protocol (`api` in docs/EXTENSIONS.md),
and the files it exports and imports (settings, rules, backups).
- MAJOR: one of those stops working as before: an old library, extension or export needs
  converting or is refused. Also bump `api` if it's the extension protocol.
- MINOR: something new that leaves those working (new features, settings, protocol additions an
  older extension can ignore), or something marked Deprecated.
- PATCH: only fixes.
- Pre-releases: 1.2.0-beta.1, 1.2.0-beta.2… sort before 1.2.0.
- The "+N" in pubspec.yaml is the build number (Android's version code); it only ever grows.
-->

## [Unreleased]

### Added
- Hon in Spanish, for Latin America and for Spain. Hon asks for a language the first time it starts; Settings › Appearance › Language changes it or follows the system's.
- A series page says which chapter numbers are missing from its list (“Missing chapters 3–4”) above the chapters and where they fall among them, counting only the languages and groups you show. Settings › Gallery page › Show missing chapter numbers turns it off.
- “Add to Hon” links: a `hon://add-repo?url=…` link (a repo page's button) opens Hon on its Add a repo confirmation, or straight on the repo when it's already added. Works on Android, iOS, macOS, Linux and Windows; on Linux and Windows a link opened while Hon runs goes to that Hon instead of starting a second one.
- Reader: manhwa, manhua, webtoons and other long strips open in continuous scroll. Settings › Reader › Reading mode for manhwa sets their mode, and Read as manhwa lists the kinds that count. So do titles whose first page is a tall strip, whatever the source calls them. The reading mode picked in the reader now stays with that series; a one-off gallery's pick changes the default.
- Settings › Extensions › (a repo): show its extensions by language and by Installed, Not installed or Updates, then **Install all**, **Update** or **Uninstall…** everything shown at once (installing several can be stopped). Settings › Extensions › Installed › ⋯ uninstalls all of them, or all in one language, and opens each repo to install more.
- Reader: a thin strip cut off the bottom of a page (some uploads split each page into a page and a 100-pixel strip) shows under that page in page modes, instead of as a page of its own. Settings › Reader › Join thin strips to the page before turns it off.
- A reader for your own library, on Android, Linux (tarball or AppImage), Windows (portable or installer) and iOS (unsigned IPA to sideload). Folders of images and CBZ or ZIP archives show up as soon as they are in the library folder; an `info.json` beside them adds titles and tags.
- No built-in sources: sites come as extensions you choose to install. Until you add one, Home, Search and Favorites say so and take you there.
- Settings › Extensions: add repos (Hon shows a signed repo's key and only accepts it from that key afterwards), install, update and remove extensions, change their settings, sign in by pasting your cookies, and run their self-tests. Passwords and sign-ins stay in your system's keyring, and an extension can only send them to the sites it declares.
- Settings › Extensions › (an extension) › Sign in: on Android, iOS and macOS, sign in on the site's own page inside Hon. It closes by itself once you're signed in and keeps only that site's cookies, in your keyring. Elsewhere, paste the cookies from your browser.
- Settings › Extensions › (an extension) › Account also covers sites that sign in with an API key: it says whether you're signed in, and signs you out.
- Settings › Extensions › (an extension) › Always add to searches: text added to every search on that site.
- A gallery that isn't available on one site but is on its mirror (E-Hentai and ExHentai, for example) offers **Open in** the other one, on the gallery page, in the reader and in the card menu.
- Search filters from extensions: a site's own search options (minimum rating, categories, removed galleries…) show in the search filters and are saved with each tab and saved search, so tabs can differ. Settings › Extensions › (an extension) › Default filters sets what new searches start with.
- Settings › Extensions shows each extension's icon and site. Its page opens with the icon, the description, where it was installed from, how many of your library's galleries came from it, and buttons to search it or open the site.
- Series with chapters, from extensions that offer them: the gallery page lists the chapters with their date, pages, how far you've read and whether they're saved, and **Continue** picks up at the right chapter. The last page of a chapter offers the next one. Download one chapter, all of them, or only the new ones; a saved series is one folder with a folder or CBZ per chapter, and shows as one item in the Library. Settings › Gallery page › Chapters sets newest or oldest first, and Settings › Downloads › Chapter folder template names the chapter folders.
- Downloads › Cancel all empties the queue of everything not finished, after asking; what's already saved stays. On phones and tablets it's under ⋯ with Retry failed and Clear finished, and it's also in the Downloads section's long-press or right-click menu.
- Settings › Downloads › Download new favorites on start also downloads the new chapters of series in your favorites.
- Settings › Network › User-Agent for extensions.
- Settings › Search › Default source: where new searches go, instead of the site you searched last.
- Favorites folders, for sites whose accounts have them: pick a folder in Favorites (Download all then takes only that folder), and choose one when adding a favorite. Turn the question off in Settings › Gallery page › Ask which favorites folder.
- Blacklists you control completely: match tags, titles, uploaders, artists, languages, page counts and more, by exact text, contains, wildcard or regex. Hide, blur, dim or always allow, in as many lists as you like, each applied where you choose. Import and export them as text or JSON. The app ships with no rules at all.
- Reader with left-to-right, right-to-left, vertical and continuous modes, two-page spreads, fit and zoom, tap zones, keyboard shortcuts, preload and auto-advance. Tablets show two pages side by side in landscape (Settings › Reader › Two pages side by side).
- Desktop layout with a sidebar, right-click menus and rebindable shortcuts, and a touch layout with bars, sheets and gestures. Switch in Settings › Appearance › Interface.
- Tablet layout, made for iPad: a floating tab bar at the top with every section and Settings at its end, which the button beside it turns into a sidebar with your saved searches (Settings › Appearance › Navigation placement). The gallery page keeps the cover and buttons on the left while the tags scroll on the right, and Settings shows its list beside the open page. Turn the two columns off in Settings › Appearance › Two columns on wide screens.
- iPhone look: a tab bar floating near the bottom with Search as its own button, the sections that don't fit under More, large titles that shrink as you scroll, iOS alerts, switches and page transitions. Choose it, or the Android look, on any phone in Settings › Appearance › Style.
- Every setting can be searched, reset and exported in Settings › Backup and reset. Logins stay in your system's keyring and are never exported.
- History: remove a single gallery from its menu (right-click, or long-press on touch), with Undo.
- Settings › About shows this changelog and every package's license, and a short "What's new" appears once after each update.
- The downloads update themselves: a new version is downloaded in the background and installed when you close the app (Android: when you leave it; AppImage: it is replaced at once and runs from the next start). iOS can't do that, so the app tells you when a new version is out. Settings › Updates lets you install automatically, ask first, only be told, or never check.
- Updates are only installed when signed by the Hon developers, so Settings › Updates › Update address can point to any mirror without risk. On Linux and with the portable Windows download, the previous version is kept, so you can go back to it.
- Sites behind Cloudflare's "checking your browser" page: on Android, iOS and macOS, Hon shows that page so you can pass it, then carries on with what you were doing. Requests to that site, Hon's own image downloads included, then go as that browser, which the site requires. Elsewhere, Settings › Extensions › (an extension) › Browser check takes the cookie and User-Agent from your own browser; it also passes the check ahead of time or forgets it. Settings › Network › Pass browser checks turns it off.
- Sites that scramble their pages (cut into shuffled pieces, or with the file encoded) read, cache and download like any other, when their extension supports it: Hon puts each page back together itself.
- The gallery page shows what the site says about a work, under About: a few lines, with More for the rest.
- Chapters have their own actions: long-press one (right-click on a computer) to read it, mark it read or unread, **Mark earlier ones as read**, or delete it. **Select** there picks several: long-press another to take the ones between, or use Select all, then mark them read or unread, download them or delete them from disk. Continue skips chapters marked read, and History doesn't list them. Settings › Gallery page › Long-press on a chapter can select right away instead.
- While a site's request limit holds things up, the spinner and Favorites › Download all say so, with about how long it will take.
- Settings › Downloads › Find every favorite before downloading (on by default): Favorites › Download all reads the whole list first, so downloads don't use up the site's request limit while it reads.
- Extensions for sites that only answer a real browser now work on Android, iOS and macOS: Hon reads what such a site needs from a page you don't see, and shows you the site's own check (a CAPTCHA) when it asks for one.
- Extensions can come as `.honx` packages that bring their icon and data files along. Settings › Extensions › Install from file, repos, updates and Load for development take them wherever they take a `.js` file; for development a package's folder works too.
- Library: swipe sideways to move between categories; the next one's titles follow your finger. Turn it off in Settings › Library › Swipe between categories.
- Library: it opens on the category you left it on. Settings › Library › Library opens on can bring back All every time.
- Extensions update by themselves. Hon looks at the repos you added when it starts, when you come back to it after a few hours, and when you open Extensions, installs what's new and says what it updated. Settings › Extensions › Extension updates can change that to only telling you (a notice, a count on Extensions, and Update or Update all beside them) or to not checking at all. The page says when it last checked.
- Extensions installed from a file get updates from a repo you added that has them, and count as from that repo afterwards.
- Extensions: a checkup. Settings › Extensions › Check all, or Check on an extension's page, runs each site through what Hon does with it: lists, feeds, covers, search, a title page, its link, the first and last page of a chapter (decoded on this device), suggestions, filters and the extension's own tests, and shows what passed, what failed and how long each took. Copy or Save the results; when something fails and the extension says where to report problems, Report a problem opens a new issue there filled in with them. Nothing is sent by itself, and never cookies or sign-ins. A site behind a browser check you haven't passed, or that needs you signed in, shows as blocked rather than broken.
- Settings › Appearance › App size: makes everything bigger or smaller (icons, spacing, bars, covers), not only the text. It changes when you lift your finger. On narrow screens the gallery page puts Read on its own row, the phone bar shows fewer sections, and the search box hint shortens, so nothing is cut.
- Removing a feed or deleting a saved search shows Undo. Resetting your feeds (Settings › Feeds) asks first.
- Linux and Windows: signing in on a site's own page, its browser checks (Cloudflare's "checking your browser"), and extensions that need a hidden browser page (Comix) now work there too. The page opens in a window of its own, with a fresh profile that is gone once it closes. Linux uses WebKitGTK when it is installed (`webkit2gtk-4.1`); Hon says so when it isn't and still lets you paste cookies. Windows uses the WebView2 Runtime that comes with it. The window says at the top what it is for and that it closes by itself; when the page fails, stays blank for 10 seconds, or a browser check hasn't passed after 20 seconds (a VPN or blocker can stop it), it says so and offers Reload. Hon's own page shows the same.

### Changed
- A new logo and app icon: an open book with a ribbon marking the page.
- Library: a series read to the end no longer shows its chapter count or language on its cover. Settings › Gallery grid › Show chapter count and language on read series brings them back.
- A series shows one copy of each chapter by default (Settings › Gallery page › One copy of each chapter); its filter icon lights up only when copies are hidden.
- History is a list under day headings (Today, Yesterday, then the date): one row per series with its cover, the chapter and page you reached and the time. Tap a row for the series, ▶ to carry on reading, the bin to remove it (the chapters you read stay read; Undo puts it back). Search it from its bar.
- Less text everywhere: settings, Extensions and its pages, Backup and reset, Library, Updates and About drop the explanations under their rows, Settings categories lose their subtitles, and empty pages and confirmations say it in a few words.
- Settings › Extensions › Repos: each repo shows its extensions' icons, where it lives in a few words (github.com/owner/name) and how many you installed from it, with a green or yellow shield for signed or not. Its page shows the key fingerprint, **Copy link** and **Remove repo…**, and each extension in two lines.
- Android: Hon connects through Cronet, Chrome’s own network code, built into the app (about 6 MB). Some sites behind Cloudflare turned away Hon’s connections and not Chrome’s: BaeToon’s and Manga Ball’s covers and pages load again. Settings › Network › Connect through Chrome’s network code turns it off; with a proxy set, Hon connects as before.
- An extension's checkup also opens a random chapter of a few other titles and loads its first page, so chapters a site lost here and there show up (as a failure, or a warning when the extension explains it).
- An extension's checkup warns when a title page has no cover though its list showed one, and checks that the title page's own cover loads.
- Each install passes as a common desktop browser of its own, drawn at random on first start (Chrome, Edge, Firefox or Safari on Windows, macOS or Linux), instead of every copy of Hon saying the same thing. Sites can’t block Hon by its User-Agent, and its version keeps up with that browser’s releases. Settings › Network › Browser Hon passes as shows it, picks another or draws again; downloads and repos use it too (they said “Hon/0.1”).
- Browse fits many sources: each is one line, so a site with 17 languages says “English +16” instead of listing them all, and every row is the same height. Signed-in sources show a small icon, and pinning moved to the row’s menu (long-press, or right-click on desktop).
- Browse › Languages picks the languages you read: only sources in them are listed (sources that name no language stay), and your language comes first on each row. Nothing is hidden until you pick.
- Browse puts your recently opened sources under Recent, and sorts the rest by name, last opened or most opened (Settings › Browse). Opening a source is remembered only while Settings › Privacy › Keep reading history is on.
- Browse’s search finds sources too: on phones, typing a source’s name offers to open it; on desktop, the list narrows to matching sources as you type.
- The library no longer shows how many titles it holds under its title. Settings › Library › Show how many titles there are brings it back.
- Updates: when the last check ran (“Checked 3 minutes ago”) is now the first line of the list, so the title is the same height as on every other page.
- Covers no longer change size when you pinch the grid. Settings › Gallery grid sets their size, and on desktop Ctrl + wheel still does.
- On phones, the list that opens from a setting or a ⋯ menu shows its heading small and grey with a line under it, so it no longer looks like one more option.
- On phones and tablets, a setting with a few choices shows the current one on the right of its name with a ▾ (› with the iOS style), like a dropdown, instead of in colour under the name where it looked like a link. Its explanation runs across the whole row below.
- Browser checks ask you less: Hon gives a check 30 seconds out of sight (was 20), and tries once more on a fresh page when the site was too slow to show its check at all. A check that asks you to tick Cloudflare's box is handed to you right away.
- A passed browser check keeps working across the whole site: Hon's requests to its other addresses, and ones where an extension sets its own browser name, now go as the browser that passed it, so the site doesn't ask again.
- Extensions › (an extension) › Browser check says when the check last passed and how long the one before lasted, so you know when the next is due.
- Browse is your list of sources with one search bar on top: type and press Enter to search every source at once. Tapping the bar on a phone shows your saved and recent searches first. Each source's page has its own bar that searches only that source. Settings › Appearance › Search bar on Browse turns it off.
- Your own lists and searches kept as tabs are now **Feeds**, a section of their own you can add to the navigation (it's added after Browse if you had any). Settings › Feeds › Where feeds go puts them back as tabs in Browse. "Pin to Browse" is now **Add to Feeds**.
- Search is no longer in the navigation by default (add it back in Settings › Navigation). Without it, the search box, Ctrl+K and the iPhone's search button search all sources from Browse.
- Browser checks (Cloudflare's "Just a moment…") are passed in a page you don't see first, so searching a site behind one usually just works. Only a check that wants a person (a captcha, more often over a VPN) needs you: the search, list or gallery says so where it happened, with **Open the check**. Settings › Network › When a check needs you can open it right away instead, as before.
- Library: search is an icon whose field grows out of it over the title bar (a tap elsewhere puts it away while it's empty), and the tabs are always there with All first and a **+** to make a category. Filter, sort and layout share one sheet (the filter icon), the ⋯ menu has **Edit categories** (rename, reorder, delete, check or download new chapters per category), and pulling a category down checks its series for new chapters. Settings › Library › Show how many titles each tab holds adds counts to the tabs. The setting that hid the All tab is gone.
- Extensions read big pages faster: a page's text, JSON or bytes reach the extension without being copied through JSON first. A 600 KB chapter list now costs about a third of the time it did, and a page read as bytes about 2 ms instead of 85.
- Search › Filters is for the source picked in Search's Site menu, so it no longer lists every source at the top. Where a source is chosen (editing a Home tab or saved search, and the Search toolbar on computers), it is one menu instead of a row of buttons that got crowded with a few sources.
- When an extension can't make a secure connection, the error now says why, for example that the site's certificate isn't trusted.
- On tablets and with Settings › Appearance › Style set to iOS, menus open from the button or item you touched and grow out of it, instead of over the gallery's cover (the gallery page's ⋮ and Saved, the reader's bottom buttons, home tabs, download rows and More in the bottom bar).
- On phones and tablets, the search box and buttons at the top of Favorites, Library and Downloads scroll away with the list, and small search, folder, sort and filter buttons fade into the top bar in their place, so the galleries get the whole screen. On iPhone the large title scrolls away too.
- Downloads saved as CBZ (Settings › Downloads › Save as) are now one file each: Hon reads the details and cover from inside the archive, so you can move or rename it and it keeps its title, tags and cover. The `.cbz.json` and `.cbz.cover` files older versions left beside each archive are removed when they are exact copies.
- CBZ and ZIP archives are read in place: opening one no longer unpacks it into the app's cache, where it took its whole size again and was never cleaned up, and covers aren't copied out either. The copies older versions left in the cache are removed on the next start.
- The JavaScript engine that runs extensions has about 60 more fixes for memory-safety bugs a script could trigger, and an extension can no longer escape its time limit through `eval`.
- One look across the app: corners, motion and the text of rows follow the same sizes everywhere; settings rows use the platform's body size, and ticked rows in menus are no longer tinted.
- Clearer wording: dialog buttons say what they do (Create, Rename, Delete, Keep them) instead of OK; menu entries that ask first end in “…”; “Categories…” is now “Change categories…”; names are quoted with “ ”.
- About, Gallery page and Filter behavior in Settings, and Save this search, have icons of their own instead of ones used elsewhere.
- Phones and tablets: tag chips, Select all, the chapter filter button and the Browse search box are easier to tap; long labels (settings values, reader tools, the gallery page's buttons) take two lines instead of being cut.
- With animations off (Settings › Appearance), sheets, dialogs, menus, page turns and scrolling to the top no longer animate either.
- Covers show their title over the bottom of the cover by default (Settings › Gallery grid › Layout, or each list's Layout button, brings back the title under the cover). Titles over light covers are easier to read.

### Security
- Extensions can only connect to the sites they list, and each extension's page shows them under **Connects to**.

### Fixed
- Reader: quick taps on the edges turn a page each. Taps while a page was still sliding were ignored or sent it back, and a tap's zone was taken from the page sliding in, so some opened the controls instead.
- Leaving the reader no longer makes the bottom bar jump up: Android's system bars come back as the reader starts to close (Back or the back gesture), not after. Going on to the next chapter keeps them hidden.
- Read, a chapter or a card opens the reader at once, with a spinner while the series or chapter loads; what goes wrong shows there with Retry. Pressing Read again while a series loaded opened it many times.
- Reader: pages zoom with a pinch or a double-tap whatever the Page fit; with Fit width, Fit height or Original size they didn't zoom at all.
- Settings opens on its list, scrolled to the top, when you come back to it from another section. Before, it reopened on the last page you had open there, or where the list was scrolled. Going back from a settings page to the list still keeps its place.
- Read on a series' page opens the chapter over that page instead of opening a second copy of it, so one Back leaves the series again.
- Android: browser checks can pass out of sight. The hidden page was never drawn, so Cloudflare's check never finished there and always came back to you.
- Phones: on a page only a little taller than the screen (Browse with a few sources), scrolling down left the bottom bar half folded, its icons over the gesture bar, until the finger lifted. The bar now stays up on such pages and folds only where the page scrolls far enough to hide all of it.
- Android's back swipe from a series' chapter returns to the series' page again, instead of to the Library (or wherever the series was opened).
- Downloads › Cancel all (and removing a single download) stops at once: a chapter still waiting on its site no longer goes on to create its series folder afterwards, so a series you deleted right after cancelling stays deleted, and a page that arrives after the cancel isn't saved.
- The bottom bar folds away while scrolling again after reading: coming back from the reader (or anything else that covered the whole app) left it standing until another list was scrolled.
- With the bottom bar folded away while scrolling, the gallery page's floating buttons and the round buttons on Favorites and Blacklist stay above Android's gesture bar and the iPhone's home indicator instead of sitting on it.
- Back from reading a series always returns to its page with the chapters, even when you started from a card's Read button in Search or another list.
- A site that blocks your network outright (Cloudflare's "Sorry, you have been blocked", common with VPNs) no longer opens as a browser check you can't pass; the extension says it was refused.
- On phones and tablets, a page only a little taller than the screen (Settings › Backup and reset, Navigation, Extensions, a short Blacklist or Downloads list…) can be scrolled to its end. Scrolling hid the bottom bar, the page then fit, so the bar came straight back and the last button stayed under it. The bars now only hide on pages that still scroll without them; with the iOS style, the large title shrinks under the same rule.
- The bars hide while scrolling again after visiting a short page in another section: with Settings left open on Navigation, for example, they only twitched until the app was restarted.
- Settings › Appearance › Navigation placement › Sidebar on a phone shows the side rail instead, since the sidebar left the page too narrow to use.
- Library: swiping between categories is smooth again. After each swipe (and after any setting change) the whole app was redrawn for a moment, and the tabs following the finger made the page lay itself out on every frame.
- Library: covers of the category swiped to no longer blink blank for a frame.
- Library and Downloads: once scrolled down, search and filter showed twice at the top.
- Opening the reader after visiting Filters and Favorites no longer fails in debug builds.
- Screen readers name every switch, row and button, and read the reader's page as “Page N of M”.
- On a short list the floating button (Download, Add…) folds all the way when scrolled to the end, instead of stopping with its label half faded.
- Extension packages (`.honx`) zipped with `tar`, such as Windows' built-in one, install instead of being refused.
- Linux with an NVIDIA card: sign-in and browser check windows were plain white. They draw now.
- Linux and Windows: AVIF images (all of Atsumaru's covers and pages) show instead of staying blank.
- Opening a long series no longer drops a frame on phones as often: its chapter list comes a frame after the page, while the page is still sliding in, and its rows are lighter.
- Linux: WebKitGTK (sign-in windows, browser checks, hidden pages) runs in its own process, which quits 20 seconds after the last page closes, so its memory no longer stays in Hon until Hon quits. A crash there closes its pages instead of Hon.

### Internal
- The repo tool's `build` copies each manifest's `languages` into `index.json`, so apps can offer a repo's extensions by language before installing them. Older indexes still work: Hon falls back to an installed copy's languages.
- The extension engine sends requests through a `Transport` (`DartTransport` by default); `NetConfig.platform` gives the platform's client for HTTPS without a proxy or extra CAs, and Hon's own `Net` uses the same. Plain HTTP stays on Dart's client (Android keeps cleartext from Cronet).
- Extensions trust extra CAs given in `Extensions.trustedCertificates`: hon-extensions' checkup records the sites' answers through a local proxy and replays them offline (`tool/replay.sh`).
- A checkup asked for in `checkup-request.json` can be recorded: with `record` (a proxy on 127.0.0.1 and its CA, from hon-extensions' `tool/device_checkup.sh --record`), the files it tries and their images go through that proxy for that run only, and passed browser checks and hidden-page results are sent to it, so sites behind Cloudflare replay offline.
- `tool/build_release.sh` builds with `HON_UPDATES=true`, uses fixed file names (`hon-android-<abi>.apk`, `hon-linux-x64.tar.gz`, `.AppImage`, `hon-windows-x64.zip`, `-setup.exe`, `hon-ios.ipa`), refuses files under 8 MB, and writes `update.json` signed with `~/.config/hon/update-key.pem`, then checks it with `tool/update_manifest.dart verify`.
- Windows and iOS are built by `.github/workflows/build.yml` on each `v*` tag (unsigned); `tool/build_release.sh --ci <artifacts>` checks them against the commit, scans them and signs them into the same `update.json`. The workflow also runs the Windows updater tests on real Windows.
- `Source` (`lib/sources/source.dart`) is the interface every source implements, with optional capabilities for lists, sorts, favorites, tag suggestions and account blacklists.
- Extensions run in our own QuickJS-ng binding (`packages/qjs`) through a sandbox shared with Shu (`packages/extension_engine`): a background isolate per extension, time and memory limits, rate limits, a cookie jar, secrets as placeholders, signed repos and the `repo` tool for authors. Hon's protocol is in `docs/EXTENSIONS.md` and `types/hon.d.ts`.
- `packages/qjs`'s build hook skips builds that ask only for data assets; `flutter run` used to fail with "HookConfig.code should only be accessed when building code assets".
- `packages/qjs` keeps the memory limit in its own allocator, so running out of memory is always reported as such (macOS CI saw it as a nameless error), and a stop that comes while an engine restarts no longer kills the worker. QuickJS-ng 0.18.0 is patched (`third_party/quickjs-ng/patches/`): running out of memory while an object's properties grew crashed the app. A second patch, from Telegram's QuickJS-ng fork, keeps a script from escaping its time limit and Stop by swallowing the interrupt (in a Promise executor, for example), which let an extension keep a core busy until the app quit.
- Extension manifests can declare `alsoOn`: other extensions with the same items under the same ids.
- Extension manifests can declare `filters`, which arrive in `query.filters` with every key filled in (docs/EXTENSIONS.md, Search).
- Extensions get `host.crypto`: hashes, HMAC, PBKDF2, AES (CBC, ECB, CTR, GCM) and CryptoJS's passphrase format, with hex, base64 and byte encodings (`packages/extension_engine/README.md`, Crypto).
- Browser checks: `host.fetch` recognizes Cloudflare and DDoS-Guard check pages, asks the app to pass them (`onBrowserCheck`), keeps the cookie with that browser's User-Agent per host and retries once; `browserCheck: false` opts a request out. A manifest's `browserCheck: true` shows the section on the extension's page from the start.
- Images from extensions can carry `xor` and `scramble`; Hon undoes the XOR, asks the extension's `unscramble` where each piece goes and rebuilds the page in a background isolate (`lib/core/unscramble.dart`, docs/EXTENSIONS.md, Scrambled pages). Items' `description` is now kept and shown.
- Extensions get `host.browser.run` (a value from a hidden page: Android's own WebView in `HiddenWeb.kt`, WebKit on Apple), `host.browser.check(url, { cookies })` for a site's own check page, `response.bytes()` and `host.crypto.inflate`. `onBrowserCheck` now also gets the cookie names (empty for Cloudflare's).
- Extension manifests can carry an `icon` (a data: link, at most 64 KB) and a `site` for Open site. The `repo` tool copies the icon into `index.json`, so a repo page shows them before you install.
- `lib/ui/tokens.dart` holds the corner, motion and text scales; `test/ui_style_test.dart` checks the source against them and the wording rules, and `test/ui_audit_test.dart` opens every screen and menu in 8 layouts (desktop, Android, large text, iOS, tablet, App size 150 %) for overflow, cut labels, unnamed controls, touch targets, contrast and menu wording. `AUDIT_SHOTS=dir` saves screenshots.
- `--dart-define=HON_FRAMES=true` logs each frame's build and raster time (`HONFRAME` in the log) for measuring on a device.
- Linux: `HON_WEB_LOG=1` (or a file path) logs what each web page loads and which requests fail.
- Desktop web pages over the `hon/web` channel: `linux/runner/web_pages.cc` (WebKitGTK through `dlopen`, loaded off the main thread on first need) and `windows/runner/web_pages.cpp` (WebView2 SDK pinned by hash, static loader, InPrivate profile per page). Hidden pages take the extension's cookies for the site (`Extensions.browserRun` gets them) and skip images, also on Android. `integration_test/web_pages_test.dart` drives the real runner (Linux under Xvfb; Windows in CI).
- `packages/avif`: dav1d 1.5.5 and libavif 1.4.2 built from source (C only) on Linux and Windows, where Flutter has no AVIF decoder; `HonBinding` hands AVIF to it for every image provider.
- The changelog follows Keep a Changelog 1.1.0 and versions follow SemVer 2.0.0 (rules in the comment at the top). `tool/changelog.dart release` writes the comparison links, `tag` tags the release `vX.Y.Z`; versions compare in SemVer order (`beta.2` before `beta.10`). An extension's `manifest.version` must be a full semantic version.
- `RowIconButton` (desktop.dart): an icon button for rows repeated down a list, a third of an `IconButton`'s widgets. `Gallery.key` and `seriesKey` are built once per gallery, and the chapter caches keep one entry per series instead of the last one only.
