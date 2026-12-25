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
- Migrate library, in Library › ⋮: scan the whole library for better copies and for titles whose source no longer works, or pick one of the sources your titles are from, installed or not, and move everything out of it. It says which sources are uninstalled or not answering. Each title goes to its best copy, ranked as Compare sources does, so you never pick where to yourself. Each title is asked of the sources likeliest to have it, then of more while that finds a better copy; Hon learns which they are as it goes, leaves out sites that stop answering, doesn't wait for slow ones once a title has a copy, says about how long is left, and goes on while you do something else. A title only moves for a real gain: filled gaps, three new chapters or more, a source that fell behind, larger pages, or one of your preferred sources. Much larger pages count for more than a single extra chapter, but never cost you a chapter you have. Once every title has its first answer, it keeps asking the other sources for larger pages (Settings › Search turns that off). You see each title's copy and the better one side by side before anything moves: titles clearly better elsewhere are ticked, those with fewer chapters, another author or read chapters missing wait for you to check them, and one button moves them all. Any title's copy can be chosen by hand, also where nothing better was found. Categories, dates added, reading progress and reading settings go along, downloads stay in Downloads, and Undo puts every title back.

- A new install asks whether to show or hide adult content. Filters › Adult content changes it later: Show, Blur or Hide, and Show for everyone who isn't asked. It goes by the sites that say they're for adults only, the catalogue's content rating, and a list of tags you can edit. With Hide, adult-only extensions leave a repo's list and adult-only sources are left out of searches of all sources, each with a count of how many. Extensions say so with `adult` in their manifest.
- Filters › Apply to Updates and Apply to History: hide, blur or dim there too, off until you turn them on. What's hidden from Updates also leaves its badge and the notification of new chapters.
- Android: Hon asks where to keep your library, on the first start and once after this update: a **Hon** folder in the internal storage, where any file app finds it and which stays if you uninstall Hon; a folder of your choice, on an SD card too; or inside the app, where it was. What you already have can be moved along, each title checked before the old one goes, and Settings › Downloads › Library folder changes it later. The first two need Android's “All files access”.
- Import your own comics: Library › More › Import files… or Import a folder…, also offered while the library is empty. Hon finds the titles in CBZ and ZIP archives and folders of images, puts numbered chapters together as a series (chapters kept in volume folders too), and shows what it found first: rename a title, leave one out, join titles into a series or split one, add chapters to a series you imported before, and pick categories. Names, numbers, people, genres and the summary come from `ComicInfo.xml` where there is one. Your files are copied into the library folder and never changed (on Android with “All files access” they're read where they are, with no copy in between); each copy keeps its details inside, so its reading stays when you move or rename it there. What's in the library folder already is added where it is. Stopping keeps the titles that are done and leaves nothing half copied. CBR, RAR, 7z, PDF and EPUB aren't read; the page lists what it left out and why.
- The reader reads on from one chapter into the next, in continuous scroll and when pages turn alike: past a chapter's last page comes a gap that says which chapter ended and which begins, then the next chapter, loaded as you near it; scrolling up past the first page brings the one before. Settings › Reader › Read on into the next chapter turns it off, and the gap then offers the next chapter with a button.
- Browse opens on a catalogue of manga, manhwa and manhua to find something new to read: Trending this week and this month, Popular all time, Top rated, Latest updates and New series, each a tab you can rename, filter (type, genres to include or leave out, tags, people, status, year, content rating, languages it's out in), duplicate, reorder or remove, and new ones from the tab's menu. Tapping a title shows what the catalogue knows of it and finds its best copy on your sources, by every name it goes by; Read and Add to library use that copy. Its genres, tags and people open the catalogue narrowed to them, which you can keep as a tab. Titles in your library are marked, your filters apply to it (Filters › a rule's "Only on" › Catalogue), and a search looks on your sources or, with Catalogue beside My sources, in the catalogue by name; a search of all sources that finds nothing offers it too. The data comes from [MangaBaka](https://mangabaka.org), with Latest updates from [MangaUpdates](https://www.mangaupdates.com)' releases; pages seen are kept for a day. Settings › Browse › Catalogue turns it off, and Browse opens on sets whether Browse starts on it or on Sources. Titles show by their English name when MangaBaka has an official or main one; Settings › Browse › Titles in the catalogue › Original shows the original. A title's page fits its name beside the cover (a tap shows it whole, another cuts it again), lists who wrote and drew it a row per role, and has Read and Add to library as one wide row under them.
- Best versions looks for the title you searched under its other names on the sources that didn't find it: the English, romanized or local name a site lists it under, one search per language. Extensions can list every name a title goes by, with its language (`altTitles`).
- In continuous scroll, a chapter opens again exactly where you left it, partway down a long page too, instead of at the top of that page; turning the screen or changing the reading mode keeps the place as well.

### Changed
- The Library has a new look. It opens on large covers of the books you're reading in the category, the last read first: swipe through them (on a PC, click one or use the arrow keys) and Continue opens the page you left. As you scroll, the cover shrinks into a slim line with the book and its button; opening the search slides them away, and closing it brings them back. Tapping a category slides to it, as swiping does. The categories are the page's title, with the title over each cover below them, how many chapters are left under it, and a ribbon as long as what you've read. Settings › Library › Books you're reading makes it one line or turns it off, and Settings › Cover grid › Ribbon showing how far you've read turns off the ribbon.
- Covers fit the screen by themselves: three across on a phone, four to seven on a tablet or PC, in every list. On a phone you pick 2, 3 or 4 covers per row (Library › Filter, sort and display › Display, or Settings › Cover grid). A Cover width you set stays.
- A big library shows its covers and downloaded marks as soon as Hon opens, instead of after reading every file again: Hon remembers what it read and only reads what changed. The first start after this update still reads everything once, faster than before.
- Library › More › Rescan folder reads every file again, also those that look the same.
- An extension's checkup says “Blocked”, not “Failed”, when the site refuses the network you're on, as many do with VPNs. It stops there and says so, instead of offering to report the extension.
- Best versions is easier on the eye: bigger covers, the best copy's source with its chapters and last update, and the other sources as small icons. Tap a title to compare them in columns, the next best five first and then all, with how wide each one's pages are. The menu beside the heading picks what makes a copy the best: Most chapters, Newest or Largest pages (Settings › Search too, where Largest pages was Sharpest).
- Best versions puts the title you searched for first, by any of its names and even with a letter wrong, instead of the one most sources have. A search with a typo or only part of a name also looks for that title under its other names, so its versions in other languages show too, when it's clear which title you meant.
- Best versions measures pages better: by their width, so a double page doesn't pass for a sharper copy, on up to three pages from different parts of a chapter when copies are otherwise as good, and it downloads only the start of each page where the site allows it.
- Settings pages show the few settings most people use first, with the rest under More options at the end of the page: Appearance, Cover grid, Title page, Reader, Library, Search, Downloads and Network, and the reader's own settings. One you changed moves up with the first ones, and searching Settings still finds them all.
- Dates say weeks, months and years (“3 weeks ago”, “13 months ago”) instead of hundreds of days.
- Double-tap in the reader zooms in and out smoothly, in every reading mode, as do the zoom keys and buttons.
- A tap in the middle of the page shows or hides the reader's bars sooner, a double-tap still doesn't show them, and on Android they no longer jump when the system's own bars come in.
- Settings no longer says “gallery”: Gallery grid is now Cover grid and Gallery page is Title page, and Downloads sets how many downloads run at once.
- Android: sites checked out of sight (a hidden browser check, a site that needs a browser) no longer make Hon stutter: their pages run in a process of their own, which closes 15 s after the last one, and start with the source's own cookies. The pages tell Hon when something on them changes instead of Hon asking several times a second, so a check that passes is noticed at once. A source that hands such a page a lot of HTML, or reads a lot back from it, no longer closes Hon. Hon's requests carry the same browser hints as its web view.
- Compare sources and a catalogue title's best copy no longer wait for the slowest source before searching the others again by a name just found: a site that lists the title only under its English name finds it as soon as another site gives that name.
- Hon uses about 30 MB less memory: one network engine for the app and its extensions instead of two, saved chapters share their series' tags and description instead of copying them, a series' chapters share the names of their groups and languages, and fewer decoded covers are kept once they're off screen.

- Title pages are new, for a catalogue title and a series alike. On a phone the cover fills the top with the title over it; on a tablet or PC the cover sits beside the title over a blurred copy of itself. Under the title, one line of figures (★ score, chapters, year, names; a series' rating, chapters, how many you've read, when it last updated), then Read and the library, favorite and download buttons, then tabs: About, Versions and Similar for a catalogue title, Chapters and About for a series. Scrolled down, the page has no solid bar: in the iOS style the content fades out under the buttons, the title shows in a glass capsule and the tabs stay under it on glass; otherwise the tabs move into the bar beside the back button, the current one underlined. A series' tags sit under its buttons, before the chapters, cut to the tag rows like the catalogue's. About holds the description, the tags (a catalogue title's) and a details table; a chevron under the cut description or tags opens them, and closes them again; on a wide screen they sit side by side. Similar titles are a grid. A long title is cut to three lines (Settings › Title page › Title lines): a tap shows all of it, another cuts it again.
- Title pages take their accent from the cover (Settings › Title page › Colors from the cover turns it off), and the Cover setting is now Large, behind the title (the default), Beside the title or Hidden.
- A catalogue tab you haven't named is called by its sort and what narrows it, such as “Top rated · Manhwa” or “Latest updates · Manhua · Action +2”, so two tabs on one sort no longer look the same.
- When each site's browser check passed is saved in `browser-checks.json` instead of `extensions.json`, which holds every extension's details (1.1 MB with 167 extensions) and was rewritten after every passed check, several times during one all-sources search. The times in an older `extensions.json` move over by themselves; an older Hon reading the new files just doesn't show them.
- An extension that runs out of time says what it was waiting on: "The extension took too long, waiting on a browser check at www.example.com for 52 s".
- Titles that differ only in spacing or punctuation count as the same in Best versions and Compare sources ("The Extra'sAcademy" and "The Extra's Academy").
- Best versions shows a row per language: the first is in your languages (or, with none set, the language you searched in), and each row's best copy is the best one in that language, counting only its chapters. Settings › Search › A row per language puts them back together.

- Linux: Hon uses your desktop's interface font (Adwaita Sans on GNOME, for example) instead of whichever font fontconfig picked for Roboto; Settings › Appearance › Font still sets your own.
- Your library and reading history are kept in `hon.db`, a database, instead of `library.json` and `history.json`: with a big library Hon opens sooner and uses less memory, a page turn saves only that chapter, and a series' chapter list is read when it's opened. Both files are brought in once and left as they were, so an older Hon still opens them; if an older Hon changes them later, those changes come in again the next time this one starts.
- The first start after the update opens at once and says "Updating your library…" while the library and history come in; what you read meanwhile is kept.
- History reads its list a page at a time as you scroll, and its search looks through everything read, so it opens at once however much you've read.
- New library categories get ids that can't clash with categories made elsewhere (an older Hon's `library.json`).
- Android: a web page a source opens out of sight (KuManga reads each chapter through one, browser checks run in one) is kept for a minute once it's done and used again, instead of a new one being made each time, which held up the screen for up to a tenth of a second.

### Removed
- Nine settings that asked you to tune how Hon works inside. It now always uses what was their default: in Search, All sources: how many search at once, Recent searches to keep, Titles to compare and Results per source to open; in Library, Sources checked at once; in Downloads, Fill CBZ downloads in the cache, Pages at once per download, Retries per page and Find every favorite before downloading.

### Fixed
- Moving a title to another source keeps when you last read it: sorted by Last read it stays in its place, and History lists the copy in your library instead of the one it came from.
- Deleting a title waits for a move of the library, or for chapters being added to it, instead of leaving part of it behind; a CBZ download cut off by a crash leaves no `.part` file in the library.
- Big libraries: a scan after many titles changed at once no longer freezes the screen, 273 to 28 ms with 390 of 3000 titles on a PC.
- Screen readers no longer lose track of Library or Downloads when its titles come or go while another page is open.
- Deleting a comic of your own from disk takes it out of the Library too, instead of leaving a cover that can't be opened.
- Best versions no longer splits a title in two rows because one source also lists another edition of it under the same name (Tower of God and its Book Version), and no longer takes short works by different authors for one title because their translated names and few chapters are the same.
- One slow source no longer holds up Best versions, Compare sources or Better sources for minutes: each gets a minute, then the rest go on without it, and what it finds still joins when it comes.
- A misspelled title that only one source finds is looked for by its other names on the rest too.
- Compare sources: a copy a filter hid while the sources were being searched is back as soon as the filter goes.
- Your filters always apply to Best versions, Compare sources and Better sources: a copy whose own page has a tag you hide is left out wherever the source listed it, one found under another name goes as soon as a filter hides it, and Blur and Dim work there too.
- Best versions no longer shows a title twice in one language because a source lists it twice, or because some sites credit its authors by their pen names and others by their real ones, and a copy with a misnumbered chapter (a “6235” among 640) no longer counts as the one with the most chapters.
- Covers in a search of all sources and in a catalogue title's Similar tab follow Settings › Cover grid › Layout like everywhere else, with the title over the cover by default, instead of always having it underneath.
- Updating many extensions no longer brings up one message after another, a minute's worth of them: what's waiting is said once, what was installed or needs your OK once at the end, and a new message replaces those still waiting to show.
- A title's page no longer offers Details in its ⋮ menu, which only opened the same page again.
- Opening a chapter again no longer shows its long pages squeezed flat, or another part of the chapter, while the reader slides in: it opens on the right place at the right size, in continuous scroll and with pages fitted to the width.
- Leaving a chapter with long pages and going straight back in shows the page at once instead of a black screen while it slides in.
- A chapter whose last pages show together (two pages side by side, or thin strips joined to a page) counts as read once you reach them.
- Double-tapping a continuous strip you had zoomed out goes back to normal size instead of zooming far in, and zooming in a later chapter keeps your place.
- Settings pages open at their top instead of as far down as the last page was left.
- Extensions taken out of their repo are no longer left behind: Uninstall all on the repo's page takes them too, under “No longer in this repo”; Extensions says which they are, and its More menu uninstalls just those.
- Pressing a tab (Library's categories, Browse, the filter sheets) shows a soft pill in the accent color around its name instead of a rectangle.
- Closing a chapter while a page was still loading and opening it again no longer shows “Page 1: Instance of 'NotWanted'” in place of the page, and Retry on a page that failed asks the site again instead of showing the same error.

- Covers no longer go blank after reading: a long strip in the reader used to push every cover out of memory, so going back loaded them all again. Opening a title from a list shows the list's cover at once while the bigger one loads.
- In continuous scroll, a chapter scrolled to its end is at its last page even when its last images are short (a credits banner): it counts as read. Before, the page across the middle of the screen counted, which a short last page never reaches, so the chapter stayed unread until the page slider was dragged to the end.
- A tag longer than the screen (several people a site gives as one name) wraps inside its chip instead of running off the page, and the people under a title name each person once.
- No word of a label breaks across lines any more. With the system's bold text on, the credits on a catalogue title split "Story" over two lines, and text measured to size a column, a fold or a bar came out narrower than drawn in eleven more places. In Spanish with large text or at a large App size, the bottom bar's "Configuración", the card menu's "Seleccionar", the reader's "Automático" and a settings value beside its title broke mid-word too. Now such a label is drawn a little smaller, a settings value or a Move here button goes under its text, and the Navigation settings leave out a row's icon when its name needs the room.
- Covers load at most three at a time, the ones last scrolled to first and those on screen top left first, and a cover whose tile was scrolled away before its turn is no longer fetched: a fast fling through a grid no longer leaves the screen waiting behind dozens of covers it passed, and after the filters change the covers on screen no longer wait behind the ones below it. Covers on a page you can't see (Library while you're in Browse) wait until it shows, and a cover that failed to load waits to try again without holding up the others: saving a filter in Browse no longer left its covers waiting several seconds behind Library covers that wouldn't load. A cover that leaves the screen, or a reader page of a chapter you left, stops downloading at once instead of finishing in the background, and so does a page of a download you remove; a paused download still keeps the pages already on their way.
- A cover that failed to load is asked for again the next time it's shown instead of staying broken.
- Hon builds on Linux distributions with an older Pango (before 1.56), such as Ubuntu 24.04 and Debian 12.
- A page or cover that a site sends very slowly no longer holds a download, or the reader, for hours: past 5 minutes it fails, and a download tries it again, which may get it from another mirror. An app update that arrives only a few bytes at a time now fails instead of waiting for good.
- An all-sources search no longer rebuilds every row on screen each time a source answers, only that source's row; answers that come in close together show together, at most every tenth of a second. Best versions is worked out as answers come in instead of each time the screen is drawn, and a row of it is drawn again only when it changes: opening one no longer redraws the others. Compare sources likewise groups and compares a title's copies as they come in, on another thread, instead of each time it's drawn. Better sources checks each title as Compare sources does, so the two always agree, and redraws only the row of the title it checked. A change to how many sources are searched at once applies to a search already running.
- An all-sources search does less on the screen's thread as sources answer: Best versions sends only the copies it hasn't grouped yet to the isolate that groups them, keeps each row's ranking until its copies change, and checks a result against the title's other names only when there are new ones. On a Samsung A53, these took about 40% of the frames that stalled during a search.
- Spinners and progress bars no longer repaint what's around them every frame: during an all-sources search, the "Comparing sources…" spinner redrew the whole Best versions card, every row's text and borders, about 33 times a second.
- Browse and Extensions no longer build every source's row when they open, only those on screen: with 167 extensions on a phone, the first frame of each took 134 ms and 94 ms.
- An all-sources search does less work on the screen's thread each time a source answers: each copy's languages, names and edition are worked out once instead of on every update (a fifth of that thread's time during a search on a phone with 160 sources).
- Best versions treats the same edition words in another order ("Novel Colored", "Colored Novel") as the same edition when grouping copies.
- An all-sources search no longer stutters as sources answer: Best versions groups the copies away from the screen's thread, where it took up to 13 ms each time a source answered with 160 sources.
- Coming back to Hon after it sat in the background no longer fails sources with "did not answer in 15 s": time Android keeps the app frozen doesn't count toward a site's, a web page's or a download's limit.
- Best versions counted no chapters for a copy whose chapter numbers also had uploads in another language when My languages was set: one upload per number was picked before the language.
- A site stuck on its browser check no longer holds up a search for minutes: a check out of sight, or a web page that stops answering, gives up at its limit, and an extension call ends within 10 minutes. Only time you spend on a check page yourself doesn't count.
- Best versions no longer waits for the slowest source, and its "Comparing sources…" row stays put until every source has answered instead of blinking.
- Hon opens much sooner with many extensions installed: their code is read the first time each one is used, not all at startup. With 167 extensions on Linux the window showed after about 2 s, now about 0.6 s.

### Security

- Android: a hidden page an extension opens with your sign-in for its site keeps its cookies in a store of that extension's own, so another extension's page on the same site can't read them. Other hidden pages still share one store, which costs no extra memory. Needs a WebView with profiles: older ones keep sharing.

### Internal
- The library's scan is its own module (`library_scan.dart`): it reads in parallel and returns only what changed. What it read is kept in an index in the cache (`library_index.dart`), made anew whenever it's missing or damaged. `library.dart` is split into the library, its items and reading pages.
- `LibraryWrites` (`lib/core/library_writes.dart`) is the one way to write in the library's folder: downloads, imports, deleting and saved covers take turns with each other and with a change of the folder, names are one write's at a time, and what a crash cuts off is dropped on the next start.
- `PageCheck` (`lib/core/page_check.dart`) measures a copy's pages and `imageSize` (`lib/core/image_size.dart`) reads a picture's size from its first bytes, AVIF included; `Net.getStart` and `TransportResponse.readStart` fetch only those. `Source.pageSize` lets a source whose pages come scrambled or encrypted say their real size. `VersionRanking` is the one order copies are ranked in, and `CopyInfo`/`CopyLine` (`lib/ui/best_versions.dart`) draw a copy on all four screens that compare them.
- `HiddenPage.watch`: a page that reports what changed on it (Android's, from its own process) instead of being asked every tick; `BrowserChecks` asks the others. Strings over 64 KB between Hon and the pages' process go through a file in the cache, since Binder refuses a message over 1 MB. `host.browser.run` refuses an answer over 16 MB. When the pages' renderer ends, their calls fail and the process stays, instead of the process crashing. `integration_test/hidden_pages_android_test.dart` runs on the Android emulator in CI.

- Text that sizes a layout is measured through `measureText`, as `Text` draws it (bold text included); the UI audit tours a bold, large-text layout and flags any word broken across lines.
- `TitlePage` (`lib/ui/title_page.dart`) is both title pages' layout; `CoverColors` (`lib/core/cover_colors.dart`) picks a cover's colour on another isolate and keeps it by the cover's address.
- `Pool(newestFirst: true)` starts the jobs asked for last first, those asked for in one go (one frame's covers) in their own order. Covers are drawn through `CoverImage`; `ImageCacheDisk` tries through `Retry` (`tries:`/`attempt:` let a caller try again itself), and a cover tries again outside `App.covers`. `BoxImage` compares by value. `Net.get`/`send` and `ImageCacheDisk.get` take a `Stop` instead of a `wanted` callback: at the gate any stop drops the request; once sent, `Stop.dropped` (removed or gone, not paused) cancels the wait for the answer and the body's read. `TransportResponse.cancel()` lets a body go unread. `NotWanted` is gone (`Stopped`). `App.covers`, a pool of three, runs every cover's download and decode (`AppImage.url`, through `BoxImage` too); reader pages keep their own preloading.
- Integration and end-to-end tests. `test/support/fake_site.dart` is a made-up manga site on 127.0.0.1 with an unsigned repo serving a real extension for it. `test/integration/` runs the app's parts together against it with no screens: installing from the repo, searching, a series downloaded as CBZs and checked on disk, reading kept over a restart, a refused page, a page that never comes, a download removed or paused mid-page, and an update from the repo. `integration_test/journey_test.dart` builds Hon and uses it only through its screens: a first start through to reading a downloaded chapter and the same after a restart with the site gone, a filter added and deleted, and a refused search retried. `tool/e2e.sh` runs it on Linux under a virtual display, or with `--android` on an emulator (never a phone), as "Hon E2E" (`io.reader.hon.e2e`, `HON_E2E=true`), beside Hon and Hon Test. CI runs it on Linux for every change (`checks.yml`, `e2e`) and on an emulator for `main`, `test-builds` and tags (`e2e-android.yml`). `main.dart`'s start after the files are read is `startHon`, which the end-to-end tests call with an app on a folder of their own.
- `SearchSession` (`lib/core/search_session.dart`) runs an all-sources search: the searches, each answer filtered once when it comes in, and a part per source told in batches (`batch`, 100 ms); the results screen's rows each watch their own. It replaces `SourceSearch`. It also works out Best versions into one `BestRow` per row, each its own part: a source's copies (series pages, the filter, `OtherNames.update`) only when that source changes, the grouping and the shown rows once per batch; `BestVersions` is a sliver that only draws them. `CopyLoader.withSeriesPages`, `OtherNames.offer` and the caches that kept rebuilds cheap (`CopyLoader.compare`'s, `OtherNames`' misses, `VersionGrouping`'s same-results check) are gone. `OtherNames` keeps an index from title key to copies, so a name learned looks up only the copies that carry it. `CompareSession` (`lib/core/compare_session.dart`) does the same for Compare sources, and `BetterSources` checks Better sources' titles one at a time on it; `Copies.groupWith` is gone. `CopyLoader.load` takes a `Stop`. `CopyFacts.of` and `chapterLanguages`' cache are gone: the sessions keep each copy's facts, and `CopyLoader` each copy's chapter languages. `test/architecture_test.dart` refuses `CopyLoader`, `OtherNames`, `VersionGrouping` and grouping in `lib/ui`, and a `build` that makes or starts a session.
- `VersionGrouping` groups on an isolate of its own for the life of a search (`_Grouper`), which keeps every copy's facts it was sent.
- `Spinner` takes `value` and `strokeWidth`, and `ProgressBar` (`lib/ui/kit/controls.dart`) is the kit's progress bar; each draws on a layer of its own. `test/ui_style_test.dart` refuses Flutter's progress indicators outside them.
- `SectionList`, `LazySection` and `SectionTitle` (`lib/ui/kit/sections.dart`): a scrolling list of sections whose long ones build their rows as they're scrolled to. Browse, Extensions and a repo's page use it; a Settings page that scrolls by itself is a `_Cat.list`, given its heading.
- `Awake` stops its ticker when the last wait is cancelled, not at the next tick, which left a timer pending at the end of a widget test.
- `VersionGrouping` (`lib/core/versions.dart`) groups an all-sources search on another isolate, one grouping at a time on the latest answers, from each copy's `CopyFacts` worked out once; `groupFacts` is the grouping itself, and `groupVersions` runs both at once. Best versions' own throttle is gone.
- `Awake` (`packages/extension_engine/lib/src/awake.dart`): a clock that counts its own 100 ms ticks, so a freeze of any length counts one tick, and follows a fake clock in tests; every limit on a wait outside Hon uses it (transports, `readAll`, downloads, web page calls and checks, the engine's call clock, image checks in Best versions). `test/architecture_test.dart` refuses `.timeout(` in `lib` and the engine.
- Extension engine: `Extension.steps` (`Steps`) keeps what each extension waited on that took 1 s or more or failed (requests, the rest of an answer, a free connection, rate limits, browser checks and pages); the extension's isolate tells the app only about those. Hon Test's telemetry logs them as `trace` for a call that failed or took 20 s or more, and web page calls that took 1 s or more as `page`. Its stall watchdog no longer counts time the app spent frozen in the background, and `tool/telemetry_report.py` drops those from older files.
- Extension engine: a call has 60 s of work (`callTimeout`) and 10 min in all (`callCeiling`); rate limits and checks out of sight count only toward the second, and the app marks time a person spends on a check page with `OnScreen`. `onBrowserCheck` takes it as a third argument. `TransportResponse.readAll` fails a body that brings less than 1 KB in a stall window.
- `BrowserChecks` gives every call to a hidden web page a limit (`answerWithin`), and closes a page that opens too late. `OtherNames` (`lib/core/copies.dart`) runs the search under other names as sources answer; `Copies.askByNames` is the one per-source loop, shared with Compare sources.
- `Extension` takes its code as `load`, called when its engine first starts; `Extensions.load` builds each source from its saved manifest and checks the files with one listing.
- The Linux runner passes the desktop font's family (`--hon-ui-font=`), and the theme asks for it alone, with no fallback families. `--dart-define=HON_STARTUP=true` logs startup to the first frame.
- `Db` (`lib/core/db.dart`): SQLite 3.55.0, built from the amalgamation in `third_party/sqlite` through the `sqlite3` package's build hook, on its own isolate. Writes are batched in one transaction, fail and retry like `JsonFile`, and a damaged file is set aside for the daily `.bak`. History keeps only each series' last reading in memory; a series' readings are read from `hon.db` when something needs them (its page, the reader, Updates, automatic downloads), and every title's unread count, downloads outside the library included, is worked out there (`Summaries`). `Db.change` and `Db.flush` keep their order in the database isolate's zone, so writes no longer wait behind a change.
- The library's chapter lists live in hon.db (`chapters`); each title's unread count, chapter count and languages are worked out on the database's isolate and kept (`summary`), marked stale in the same transaction as a reading or chapter list that changes them. `RawJson` is gone.

## [1.4.1] - 2026-12-17

### Changed

- Desktop: scrollbars stay hidden, also while scrolling. Settings › Appearance › Scrollbars shows them while scrolling or always.

### Fixed

- Desktop: Settings, Extensions and a library category's options look as they did in 1.3.0 again, with plain sections and the categories as sidebar rows, instead of the phone's separate tiles.

### Internal

- `tool/build_release.sh` builds with Cargo's home inside its neutral folder, so the HTML parser library no longer keeps the builder's home folder in its paths and passes the release scan.

## [1.4.0] - 2026-12-17

### Added

- Extensions can use more page selectors, such as `:has()`, `:is()`, `:where()` and `:nth-of-type()`; one that needs them lists `selectors4` in `manifest.requires`.
- Android: downloads go on with the screen off or another app in front, with a notice saying how many are left. Settings › Downloads › Keep downloading in the background turns it off.
- Extensions › Add › Add a site…: add a site of your own on a theme a repo offers (Madara, MangaThemesia, Keyoapp and others): its address, name, language and the theme's options, checked with a listing before it's kept.
- A site on a theme shows its address and the theme's options on its page, to change them (for example when the site moves), with Reset to go back to the repo's.
- Sites on the same theme share one copy of its code, updated once for all of them; Extensions › Updates lists theme updates and how many sites each covers.
- Android: Settings › Library › Notify about new chapters checks your library in the background at the interval in Check for new chapters, with Hon closed too, and posts a notice naming the series that have new chapters; tapping it opens Updates. Off until you turn it on, which asks for Android's permission to post notifications.
- On desktop, the reader's toolbar has zoom out and zoom in buttons, as Ctrl+- and Ctrl+=. Settings › Reader › Zoom buttons in the toolbar hides them.
- Extensions can mark a rate limit `images: true` where the site documents that its limit covers page images too: Hon's own page images, covers and downloads then share that limit with the extension's requests (`imageLimits` in `manifest.requires`).

### Changed
- Settings has a new look in the Android style: each row is a tile of its own, rounder at the ends of a group, with icons in circles, on every settings page, the Extensions pages and Library categories. Settings › Appearance, Gallery page, Reader, Browse and Library have new icons. The iOS style keeps Apple's grouped lists.
- Sources read their pages faster: pages are parsed in native code (Rust) instead of Dart, and what a source picks out of them goes to it without passing through the app.
- On touch, the bottom bar floats over the page in the Android style as it already did in the iOS style: it folds with the finger without resizing the page, and comes back as you reach the end of a list. Browse's search bar no longer hides while scrolling.

- The reader keeps pages bigger than the screen in memory at the screen's size, and in full only while you zoom in or use Original size: high-resolution pages and spreads take a fraction of the memory.
- Finishing a download reads only that title's folder instead of the whole library again, which keeps big libraries quick while many chapters download.
- When a site answers "too many requests" with a time to wait, Hon waits that long before asking it for anything else, for the extension's requests and its own page images and downloads alike. The reader's loading page and a running download say when a site's request limit holds them back.
- When a site's request limit makes requests wait their turn, the pages you read, covers and an extension's own requests go before downloads; time waiting for the limit no longer makes an extension's call time out.
- Leaving a search, a feed or a series page stops what its extension was still asking the site for, as do refreshing a feed, pausing or cancelling a download and stopping an update check or a favorites import; an extension call that times out no longer keeps running behind it. A series page that Read is still waiting for keeps loading.
- While chapters download, only the progress moves: the Downloads list, the bottom bar, sidebar and a series' chapter rows are no longer built again several times a second, and a finished chapter works out only its own series' chapter list again.
- Checking for new chapters asks a site that offers it for its list of updated titles first, and then only for the series it lists, instead of every series: much faster with big libraries, and kinder to the sites.
- A series with a very long chapter list opens with its newest chapters right away, and the rest arrive while you look.
- Extensions › Check shows whether a site's list of updated titles works.
- Extensions › Check checks four extensions at a time (never two that share a site's servers), stops checking a site once it doesn't answer or asks for a browser check, and on Android goes on with the screen off.
- Installing a site whose theme came from another repo now says to uninstall that theme's sites first, and how many there are.
- Extensions › Check no longer fails an extension over one title the site lists without chapters, or one random title the site has broken: it tries another, and warns.
- Sorting the library by Last read goes by the chapters you read: marking chapters read or hiding a series from History no longer moves it up.

### Fixed

- On Android 14 and older, Hon draws behind the navigation bar as it does on newer Android: the gesture bar no longer sits on a band of its own under the bottom bar, and pages opened on top keep a see-through navigation bar after a theme change instead of a black one.
- Update all, on the Extensions page and on the notice, asks about an extension update that would connect to new sites (an address that moved, say) instead of skipping it; before, only that extension's own Update button asked.
- An update of a site on a theme where both the theme and the site would reach further asks about each in turn and then installs; it used to stop silently after the first question.
- Exporting settings, filters, the library list or a checkup report on Android and iOS opens the system's save dialog, so you choose where the file goes. It used to be written into the library folder, which on Android is a folder the Files app can't open and that is deleted when Hon is uninstalled.
- Turning Settings › Appearance › Search bar on Browse off or on changes Browse at once; it used to keep the old bar until Hon restarted.
- In iOS style, the tab bar's labels no longer spill out of it at the largest text sizes: they grow with the text size up to 1.4×, as iOS's own tab bars do.
- Best versions, Compare sources and Better sources ask other sources a few at a time, as many as Settings › Search › All sources: how many search at once, instead of all at once; and they stop asking once you leave the page.
- In All sources, retrying a source that failed waits its turn with the others instead of searching alongside them, so the setting's limit holds.
- A download page that keeps failing is tried as often as Settings › Downloads › Retries per page says, one request each time, waiting 1, 2, 4… seconds in between; it used to cost up to four times as many requests. Pausing a download while a page waits to be tried again pauses it at once.
- Stopping "Download all" in Favorites no longer queues the page of favorites the site was still sending.
- When Hon starts, syncing favorites from your signed-in sites goes a few sites at a time, as many as Settings › Library › Sources checked at once, instead of all at once.
- A chapter read to its end stays read when it's opened again (to re-read it, from "Next chapter", or by Continue on a series read through), until it's marked unread: it no longer counts as unread again in the library, the chapter list, Updates and the Unread filter. Continue still picks it up where it was left.
- A chapter read before no longer shows pages in the wrong places when Hon's image cache held the wrong picture for one: for sites that list a chapter's pages together (almost all of them), a cached page is used only if it still comes from the page's address, and is fetched again otherwise. Pages cached by older versions are fetched again once.
- iPhone and iPad: AVIF pages (Atsumaru and other sites) are decoded by Hon itself, as on the other platforms, so they also show on iOS 15, whose system has no AVIF decoder.
- Swiping between library categories quickly works: a swipe that starts while the last category is still sliding in now moves on to the next one, instead of being ignored.
- A page built so oddly that reading it would take minutes or gigabytes (nested thousands of levels deep, say) no longer keeps a source busy: the source is told the page is too odd to read, after about a second.
- Selectors with `:nth-child()`, and ones like `li:last-child span`, find what they should: MangaFreak chapters get their dates, and MangaThemesia sites read their breadcrumbs.
- A page field with an attribute after each alternative (`a img@src, b img@src`) reads all of them, not only the first: series on Mangabat and the other MangaBox sites get their cover on either page layout.
- Sites' rate limits are kept exactly: a request no longer follows the one before it a little too closely when the device is busy and a timer fires late, and never starts up to a millisecond early.
- Searching all sources no longer runs phones with little memory out of it, which made Android close Hon and other apps (1.3.0 reached 2.4 GB on a 6 GB phone): at most 8 sources wait ready for their next use, and the rest stop at once instead of after 2 minutes; the pages a source reads are kept parsed only for a few seconds after it last looked at them.
- Android 13 and later: the “downloads left” notice shows in the notification shade once Hon may post notifications (it asks when you turn on new chapter notices).
- On Android, the first web page Hon needs after it starts (a site's hidden page, a browser check, signing in) no longer freezes it for a moment: the system's web view now starts in the background.
- With a big library, sorting it by Most unread, the end of the start-up scan and Hon's start no longer hold it up for a moment, and changing a category's sort, filter or layout works out only that category again and redraws only the library. The filter and sort sheet no longer lists every chapter's language each time it's built, so picking a sort no longer holds it up.
- With a big library or history, saving no longer holds Hon up for a moment: changing the library's sort, or leaving the reader, paused it on a phone. Coming back from the reader, History and the library's Last read order no longer go through every chapter ever read, and a series page works out again only what reading that series changed.
- On Windows, a tall AVIF page that finishes loading no longer holds up scrolling for a moment, as on Android and Linux.
- On Android, tall AVIF pages (long webtoon strips, as Eris Scans and Genz Toons serve) show instead of staying blank, and AVIF images show on Android 7 to 11, which can't open them on their own. On Android and Linux, an AVIF page that finishes loading no longer holds up scrolling for a moment.
- Closing an extension's checkup while a step still waits on the site no longer leaves an error behind.
- One download with details Hon can't read (an `info.json` from another program, say) no longer makes the whole library look empty: it's listed by its name, and everything else shows as before.
- Cancelling a series download while the site makes it wait no longer queues its chapters anyway.
- A chapter cancelled while its series' cover is fetched or its CBZ is packed no longer lands in the library, nor brings back a folder you deleted.
- Downloading a series fetches its cover once, not again for every chapter.
- Closing the reader or moving to another chapter stops fetching the pages it was loading ahead, so the next chapter isn't kept waiting behind them.
- Opening a chapter soon after starting Hon no longer freezes for a moment with a long history: the first save waits until Hon has finished reading its files.
- Reading a chapter opened from an all-sources search is smooth while the search is still going: results and Best versions that arrive meanwhile show when you come back, and a site refreshing its cookies no longer redraws the pages behind the reader.
- Reading no longer rewrites the whole history file on every page turn: the page you're on is saved every 20 seconds, when you leave the reader, and when Hon goes to the background. With a big history this was megabytes written per page.
- A save that fails for a reason other than the disk is now shown and kept too, instead of being lost without a word.
- When Hon can't save your library, history, settings, download list or extensions (a full disk, a read-only folder), it says so above every page with Retry, keeps what you did, and tries again by itself. On Linux and Windows, quitting with something unsaved asks once more.
- A damaged file no longer means starting over: Hon keeps it as `<name>.damaged-<date>`, opens the copy it took at the last start, and tells you. A history or download list Hon couldn't make sense of no longer keeps it from starting, and settings it couldn't read are no longer replaced by the defaults.
- A file Hon isn't allowed to open is left as it is instead of being saved over.
- When the keyring can't be read (locked, broken, or none running), Hon says so above every page and keeps sign-ins only until it closes, instead of saving empty ones over those it couldn't read.
- Extensions are no longer all started at once when Hon checks the library for new chapters; it asks a few sources at a time (Settings › Library › Sources checked at once).
- When the network client all extensions share stops, extensions switch to their own instead of waiting until Hon restarts, and it no longer stays open after extensions stop using it.
- iOS style: the red button of a confirmation that deletes something (Clear history, Delete every rule and others) is a deeper red, so its white label is easier to read.

### Security

- An extension updates only from a repo signed by the key it was installed with, even when that repo is served from another address; once that repo is removed, no other repo can update it. Extensions installed from a file no longer update from a repo by themselves.
- An update that would let an extension connect to new sites, or read its sign-in cookies, waits in Extensions › Updates (“Needs your OK”) and names those sites before it installs, also with “Install automatically”. Updates that reach no further still install by themselves.
- A repo's page shows another source's copy of an installed extension as **Replace**, not Update; replacing it, or installing a file or development code over it, asks first and removes its sign-in, cookies and saved data. Its settings, filters and search text are kept.
- A site from one repo can no longer replace a theme installed from another repo, which would have changed the code of every site on it.
- Development code that reloads as another installed extension is refused, instead of taking over that extension and its sign-in.
- An image or page bigger than 64 MB is refused instead of being read into memory whole, so a broken or hostile server can't make Hon run out of memory.
- A repo at an `https` address whose server redirects to plain `http` is refused, so an unsigned repo's list of extensions can't be swapped on the way.
- On Android, Hon's network stack is Chromium 155's (was 143), with its security fixes, and drops sign-in headers and cookies when a site redirects to another host.

### Internal

- The extension engine's rate-limit tests read the spacing where `SiteLimits` lets requests go (`onStart`), not when they reach the worker's transport a message hop later: a slow hop on the macOS runner made one gap look 198 ms and failed an iOS build of 1.4.0.
- `lib/core/work.dart` is Hon's one way to stop, limit and share background work (`Stop`, `Pool`, `Shared`). The all-sources search (`SourceSearch`), fetching series pages (`SeriesPages`) and loading copies on other sources (`Copies`, `CopyLoader`) moved out of the screens into `lib/core` on top of it. `test/architecture_test.dart` checks the dependency rules from the import lines. Checking for new chapters, Extensions › Check (`checkApart`, through a `Pool` that keeps sites sharing servers apart) and favorites sync and import use it too, and so do downloads (`Retry` is the one retry layer for a page). `lib/core/change.dart` is Hon's one way for a store to say what changed (`Store`, `Part`, `Derived`), with a `Watch` widget that rebuilds only for the parts it names and, in debug builds, fails when it reads a part it doesn't listen to. Settings is on it: a setting set to the value it has tells nobody, and the app root and the theme follow only the settings they use. History, the library on disk, the user's library (Shelf) and Downloads are on it too, each telling the series, category or task that changed; `Generation` and the side notifiers are gone. `test/settings_sweep/` changes, on every page the UI audit visits, each setting a widget there read, and fails if that widget wasn't built again. It checks a widget once for each setting it reads, and reads the page again when a change put new widgets in place of the ones it read.
- One place keeps each extension's rate limits and the Retry-After its sites sent (`SiteLimits` in the extension engine, on the app's isolate): the extension's worker asks it before a limited request, and Hon's `Net` asks it, through the source, for page images, covers and downloads on every redirect hop. `Net`'s own unused `RateLimiter` is gone; a limit on a host the extension doesn't list is ignored.
- Where the user is and what screens ask of each other (the section and the way back, each section's tab, search, refresh and go-to-top requests, the bottom bars, open popups) lives in one `Navigation` object (`lib/ui/navigation.dart`) in place of thirteen globals, and each test starts with a fresh one; `test/architecture_test.dart` refuses new ones. `lib/ui/desktop.dart` (2,300 lines) is now `lib/ui/kit/`, one library in nine parts (layout, pane, sections, menus, bar tools, controls, search, grid, bars), and `test/ui_style_test.dart` reads its folder too.
- `packages/hon_html` builds for the iOS simulator too (`aarch64-apple-ios-sim` and `x86_64-apple-ios` in its `rust-toolchain.toml`), which hon-extensions' iOS checkup runs in.
- What Hon says when an update of Hon or of an extension needs you is decided in plain Dart (`UpdateNotices` in `lib/core/notices.dart`, `ExtensionUpdateNotices` in `lib/extensions`), and the shell only shows it. Automated checkups (`CheckupRun`, `runCheckupRequest`) moved from the checkup screen to `lib/extensions/checkup_run.dart`, and moving a title to another source takes the history, library and settings it changes; `test/architecture_test.dart` refuses core, extension and source code that reaches the global `app`.
- Native code moves to `lib/platform`: web views (hidden pages, sign-in and browser check pages on Android, Apple and desktop), Cronet and URLSession, Android's background and link channels, the image decoder binding, telemetry's Flutter hooks and the system's folders. Core and extensions reach it through what `main.dart` hands them: `WebPages` (`lib/extensions/web_pages.dart`, with `BrowserChecks`, the plain-Dart logic of browser checks and `host.browser.run`, tested against a fake), the platform client and the folders. `test/architecture_test.dart` keeps native code out of core, extensions and sources.
- The reader's page logic (page sizes, thin strips joined to their page, spreads, continuous mode's layout, pages to load and measure ahead, and how a series opens) is a plain-Dart `ReaderSession` in `lib/core`, tested without widgets; the reader screen keeps drawing, gestures and image loading.
- One way for the library, History and Settings to say which part changed (`PartVersions`: a category, a series, the chapter settings), replacing three counters of their own; a series' shown chapters and gaps are no longer worked out again when a setting that isn't about chapters changes.
- A series' chapters (order, filter, gaps, missing, where to continue) and each library category's rows (filters, sorting, unread counts) are worked out in two plain-Dart classes in `lib/core` (`ChapterLists`, `LibraryRows`) that take the library, history, settings and downloads they read, instead of in the screens through the global `app`; History and the image cache have their own files.
- An automated checkup writes each report under a temporary name and renames it into place, text before JSON, so scripts waiting for it never read one half-written.
- One way to follow redirects (each hop checked, a limit on hops, no step down from `https` unless the caller allows it) and one capped body read, in the extension engine's `Transport`, used by Hon's network, extension repos, development loading and the checkup's recordings, which before had no time limit or size cap.
- CI checks every push to `main` and every pull request on Linux: the analyzer, the whole test suite with the UI audit, the packages' tests and a credential scan. Workflow actions are pinned by commit, and Dependabot proposes their updates.
- Extension protocol additions, all optional: `updates({ since }, cursor)`, `moreChapters` with `chapters({ id, cursor })`, `manifest.requires`, typed arrays (`Uint8Array`, `ArrayBuffer`) between scripts and the host with the `'uint8array'` output, and themes (`themes/<id>.js` with `<id>.sites.json` in a repo; `repo build` writes both forms). Unknown capability names are now ignored instead of refused. See docs/EXTENSIONS.md.
- All extensions share one network engine (Cronet on Android) on its own isolate instead of starting one each.
- Automated checkups (`checkup-request.json`): optional `jobs` and `quick`, and `checkup-partial.json`/`.txt` written after each extension so a run cut off keeps what it checked.
- Checkup reports say what the site's answers were when any were unusual (`net`: refused, limited, browser checks, server errors, timeouts, unreachable, redirected off the extension's hosts), from the extension engine's new `Extension.netTrouble` counts.
- `extensions.json` records each extension's and theme's repo keys (`keys`); older Hon ignores them. Extensions installed before take their repo's pinned keys on start while that repo is still added. `RepoClient.fetch` reports which key signed the index (`Repo.signer`).

## [1.3.0] - 2026-12-11

### Changed

- Android: swiping back no longer shrinks the page under your finger; the page goes back as it does with the back button. Settings › Appearance › Shrink the page when swiping back brings it back.
- Hon asks before downloading a new version too, not only before installing it; "Install automatically" is still a choice in Settings › Hon updates, and "Only tell me" is now the same as asking.
- Settings › Hon updates: the download button and its progress bar sit beside the version, above what's new, instead of under the changes.
- Extensions: the repos come first, above the installed extensions.
- What's new after an update: its buttons (Don't show again, View more, Close) stay in one row on phones.
- Search on phones: the site, Filters, List and Sort pills keep the same space under the search field at any text size (with larger text they nearly touched it), and are easier to tap.
- Chips, tags and choices are spaced like the other buttons, a little further apart.

### Fixed

- Swiping between library categories no longer stutters: the next category is ready before your finger moves, and it takes over only once it has slid in. With 1000 titles, a swipe used to freeze for up to a fifth of a second.
- Big libraries and long reading histories: reading no longer pauses the app while History saves (it is about four times smaller on disk), reading a chapter no longer recounts every series' unread chapters, and History opens at once.
- Many downloads: finding them on disk at start took over a minute with 300 downloaded series and now takes about two seconds, without holding up the app. A finished download no longer reads every downloaded chapter again or recounts unread chapters for the whole library.
- Selecting many titles in the library: “Select all” and each tap after it no longer freeze for a tenth of a second, and each tap redraws only the title tapped. Scrolled while selecting, the titles no longer cover the selection bar and its buttons.
- Opening the library right after starting no longer freezes with a big library: unread chapters are counted for the titles on screen (all of them only when a category sorts or filters by unread), once instead of twice.
- Typing in the library's search, and changing a category's sort or filters, no longer stutter with a big library: a key typed redraws only what changed, not every title still listed. The first change after starting no longer freezes for over half a second.
- With a big library and long History, Hon no longer feels sluggish for the first half minute after starting (menus, taps, scrolling): what it prepares for saving is now worked out in the background, in about 5 seconds instead of 47 on a mid-range phone. A save in those first seconds (after the first check for new chapters, or reading a page) no longer freezes the app for close to a second.
- Checking for new chapters no longer redraws the library for every title it checks, only when one has news.

### Internal

- `history.json` keeps a series' details once, on its first entry; older versions of Hon show the other chapters of a series without a title in History. Big `library.json` and `history.json` files are read and written on another isolate.
- The library scan runs on another isolate and reuses what didn't change (folders and `info.json` compared by date and size); big saves are joined and encoded on another isolate.
- Hon Test takes a `library.json`/`history.json` pushed to `files/seed/` at its next start (an empty `files/seed/restore` puts its own back), and `HON_FRAMES` logs each frame's vsync time.

## [1.2.0] - 2026-12-10

### Added

- Searching all sources shows “Best versions”: for titles several sources have (matched by their alternative titles too, read from the first results' series pages), the copy with the most chapters in your languages (or the most recently updated), with its chapter count, gaps, page size and last update, and the other copies one tap away. A title's row is there from the first answer, with a small icon per source that turns solid as its copy loads (the best one ringed); it names the best copy once two sources have answered, and copies from slower sites join when they arrive, and series pages loaded in the last 10 minutes aren't asked for again. Copies in your languages rank first; chapters split in parts (12.1, 12.2) count once. Novels, doujinshi, colored or book editions, and titles with the same name by other authors stay apart. Hon loads one page of each copy (from the latest chapter, kept for reading) to compare sharpness and to mark copies whose pages don't load or load slowly. “Not the same title” (long-press or right-click a copy) keeps wrongly matched copies apart. Settings › Search sets how many titles to compare, how many results per source to open, what “best” means (most chapters, most recently updated, sharpest pages), page comparison on or off, and sources to prefer or rank last.
- Moving a library title to another source: “Compare sources” in a title's menu lists every copy, best first, with “Move here”; “Better sources” for titles selected in the library checks them one by one (searching the alternative title too where the main one finds nothing) and offers to move those with a better copy elsewhere. Categories, date added, reading progress (matched by chapter number), chapter filter and reading mode go along; downloads stay in Downloads; Undo puts it back.
- Settings › Search › “All sources: how many search at once” (12 unless changed): searching all sources starts that many at a time instead of every source together.

### Fixed

- Searching all sources no longer stutters with many sources installed, and each source answers sooner: Best versions doesn't recount every copy's chapters on each update, and cookies sites set while searching no longer redraw every page.
- A repo's extension list (Extensions › a repo) scrolls smoothly with hundreds of extensions.
- On Android, Hon no longer piles up network threads and memory over time: each extension that went idle and started again had left its network engine behind.
- “Install all” in a repo no longer stops, with its buttons greyed out, when one extension fails in an unexpected way; it says why and goes on with the rest.
- Installing many extensions at once no longer stutters while saving the list.

### Internal

- Hon Test (`tool/test_apk.sh`) records where it lags, on the phone only (`lib/core/telemetry.dart`; `tool/telemetry.sh` pulls and summarises it), and can be CPU-profiled with its Dart functions named (`tool/profile_phone.sh`).

## [1.1.0] - 2026-12-10

### Changed
- Reader in the iOS style (Settings › Appearance › Style): its controls float over the page as islands of frosted glass, as in Apple’s apps: back and settings in circles with the title between them, Apple’s page slider with “Page 12 of 48” in a capsule, and the tools as icons in a capsule with auto-advance in a circle beside it (long-press a tool for its name). Settings › Appearance › Frosted bars (was Frosted tab bar) turns the frost off.
- Page bars in the iOS style: a page’s buttons float together in one glass capsule (a switch sits beside it), “more” is ⋯, the back button is a glass circle, titles are centred, and lists fade out as they scroll under the bar. On tablets the sidebar and Settings buttons are glass circles too.
- Lists in the iOS style look like Apple’s grouped lists: rounder sections, plain grey headings, and thin separators that start where the row’s text starts. Sliders in Settings (Text size, App size…) and elsewhere are Apple’s.
- Sheets in the iOS style float inset from the screen’s edges with Apple’s grabber; the library’s Filter, Sort and Display switch with a segmented control, and it and the chapter filter close with a ×. Menus are rounder, and a title’s quick actions (Read, Details…) sit in one row as in Apple’s menus.
- Series pages in the iOS style: Read is an accent capsule and the other buttons share one frosted glass capsule floating over the chapters; the facts under the title are one grey line. Tabs that scroll (Library categories, Feeds, a source’s lists) mark the chosen one with a grey capsule instead of an underline.
- Loading spinners in the iOS style are Apple’s activity indicator.
- iOS style: a main page’s large title sits in line with its buttons, as on Apple’s own main pages, and moves to its own line only when it doesn’t fit there (long names, large text).
- Downloads (Queue | Saved) and Favorites switch views with Apple’s segmented control in the iOS style: a capsule whose thumb slides to the chosen one, and follows a finger sliding along it.
- On tablets and iPads, Extensions, Settings, saved searches, Filters, licenses and a series’ chapters sit centred on the page instead of against its left edge.

### Fixed
- iOS style: a page opened from More (“Downloads”) no longer has its name cut off in the tab bar; tabs share the bar by the length of their names.
- iOS style: the tab bar and a page’s floating glass blur in one pass, so a long series scrolls as smoothly as with solid bars.
- Reader in the Android style: the tools’ names no longer run into each other with large text (“Left to right”, “Whole page”).
- Continuous scroll zooms out too: pinch, or Ctrl + mouse wheel on a computer (it didn’t zoom there at all), makes the strip narrower than the window, down to a fifth of it, centred. The series keeps that width while Hon runs, and a double-tap zooms back out to it.
- Reader: a thin piece under a page is joined to it up to a third of the page’s height (was a quarter), so covers cut into a page and its title strip show as one page.
- Reader: Ctrl + = and Ctrl + - zoom in and out, and Ctrl + 0 goes back, in page modes and in continuous scroll (change them in Settings › Shortcuts).
- Search in a page’s bar (History, Library…) opens without a flash over the other buttons; in the iOS style the bar fades evenly instead of a box cutting its glass capsule in two.
- iOS style reader: “Page 1 of 4” is easy to read over light pages in the dark theme.
- Check extensions: when the site has lost a title’s first chapter and the extension says so, Pages opens another chapter and warns instead of failing.

### Internal
- Built with Flutter 3.50.2 (fixes a Windows crash when loading and drawing at once, and Linux rendering lockups), material_ui 1.13.0, image 4.13.1, Android Gradle Plugin 9.5.3, Kotlin 2.5.0 and Gradle 9.9.3; CI on the Node 24 versions of GitHub’s actions.
- Extension engine: `NetConfig.rateLimited: false` (and `Extensions.rateLimited`) skips the sites’ rate limits, for checkups replayed from recordings, which reach no site.
- `tool/test_apk.sh` builds “Hon Test” (`io.reader.hon.test`, `HON_TEST_APP`), which installs beside Hon with its own data and never updates itself, to try builds on a phone without touching the Hon on it.

## [1.0.1] - 2026-12-09

### Changed
- iOS and macOS: Hon connects to sites through Apple’s own network code, as it does through Chrome’s on Android, so sites that turn other apps away let it in (BaeToon’s and Manga Ball’s covers and pages). Settings › Network › Connect through Chrome’s or Apple’s network code turns it off.

### Fixed
- iOS: an extension reading a value from a hidden page (KuManga’s chapters) got the page’s HTML and failed with “unexpected token”; Hon now waits for the real value.

## [1.0.0] - 2026-12-08

### Added
- First release of Hon: a reader for manga, manhwa and comics, on Android, iOS, Linux, macOS and Windows.
- Your library is plain folders and CBZ files on disk, with categories, unread counts, History and Updates for new chapters.
- No built-in sources: sites come as extensions from repos you add, with search filters, sign-in and downloads.
- A reader with page and continuous-scroll modes, manhwa in long strips, and zoom in every page fit.
- Every filter and blacklist is yours to write, import, export and turn off, and nearly everything else is a setting.
- In English and Spanish (Latin America and Spain).

[Unreleased]: https://github.com/mtgims/Hon/compare/v1.4.1...HEAD
[1.4.1]: https://github.com/mtgims/Hon/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/mtgims/Hon/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/mtgims/Hon/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/mtgims/Hon/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/mtgims/Hon/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/mtgims/Hon/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/mtgims/Hon/releases/tag/v1.0.0
