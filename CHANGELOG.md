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

- One "- " line per change, for someone who reads comics and has never seen the code. Say what
  they can do now, or what no longer gets in their way, in everyday words. No file names, numbers
  of milliseconds, or words like cache, isolate, parse or thread: those go under Internal.
- Added, Changed and Removed: a short headline in bold, then a sentence or two. The app shows
  the headline as a title. The biggest change goes first.
- The headline names the thing or says what changed. No slogans, no selling ("beautiful", "at a
  glance", "your way"): a reader who sees only the headline knows what it's about.
    Good: "- **Import your own comics.** Reads CBZ files and folders, and groups chapters into series."
    Bad:  "- **Your comics, your way.** Enjoy a whole new way to import."
    Bad:  "- Refactor tap handling in reader_screen.dart."
- Fixed and Security: one plain sentence, no headline. Fixes to something not released yet are
  part of its own entry, and several small ones about the same thing are one line.
- The whole entry stays under 260 characters. test/changelog_test.dart checks these.
- Mention the setting or screen by its name in the app (Settings › Section › Name).
- `code` (under Internal), **bold** and [links](https://example.org) are fine. No nested lists.
- Don't add a version yourself. To release, run:
    dart run tool/changelog.dart release 1.2.0
  It moves Unreleased under "## [1.2.0] - <today>", updates the comparison links at the
  bottom and bumps pubspec.yaml. Commit, then "dart run tool/changelog.dart tag" tags it v1.2.0.

Versions (semver.org): MAJOR.MINOR.PATCH. What Hon promises to keep working, its public API:
the library on disk (folders, CBZ, info.json), the extension protocol (`api` in docs/EXTENSIONS.md),
and the files it exports and imports (settings, rules, the library, and full backups:
`.honbackup`, whose format is in lib/core/backup.dart with a version of its own).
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
- **New Library.** It opens on large covers of the books you're reading. Swipe through them and tap Continue to open the page you left. As you scroll down, the cover shrinks into a slim bar.
- **Blurred cover on phones.** Behind the Library's large covers is the one in the middle, blurred, as on computers. Settings › Library can turn it back to its colour alone.
- **New look on computers.** The Library shows the picked title beside your covers, with its chapters: click a cover to see it, double-click to read. It can also be a list you sort by column. A title's chapters sit beside its cover in a wide window.
- **Browse on computers.** Click a cover to read about it beside the others, and add it or start reading from there. Browse's lists are in the sidebar, with Genre and Type menus on top. Settings › Browse turns the side panel off.
- **Search on computers.** Type in the sidebar's box. A search of all your sources lists each title once, with the languages it's in. Beside it are the best versions in each language: pick another copy with Use this.
- **Updates and History on computers.** Both are tables by day, with the picked title and its chapters beside them. Double-click a row to read. Ctrl+click several to mark, download or remove them together. Updates can show unread chapters only.
- **Save a page.** Hold a page in the reader, or right-click it, to save the picture as the site made it. Load again fetches a page that came broken.
- **Not reading now.** Hold a big cover at the top of the Library to take that title off. Your place stays, and the title comes back when you read it again.
- **Choose what downloads next.** Hold a waiting download, or right-click it, and pick Download first or Download last. On computers it works for several selected too. The order stays after a restart.
- **The pointer gets out of the way.** On computers, the mouse pointer hides while you read and comes back when you move it. Turn it off in Settings › Reader.
- **Chapters that vanish are kept.** When a site suddenly sends only a few of a library title's chapters, or another title in its place, Hon keeps the ones you had and says so on the title's page. Use it anyway takes the site's list.
- **Skip pages and chapters.** Buttons beside the page slider go to the next and previous chapter. On computers, Shift with a click or an arrow key skips ten pages, Ctrl a whole chapter, and holding the button keeps turning. Settings › Reader sets how many.
- **Chapters in the reader.** The list button shows the series' chapters, over the page. Pick one to read it, or click the page to go back to it. On computers the pin keeps the list open beside the page.
- **Downloads on computers.** The queue is a table with each download's progress. Ctrl+click several to pause, resume or remove them together. Saved shows the picked title beside the covers.
- **Favorites and Feeds on computers.** Favorites shows the picked title beside the covers, with the sites, search and folders in one bar. Feeds has Add a feed in the sidebar, and a menu to duplicate, move or remove the open one.
- **Filters on computers.** Your rules are a table that says how many library titles each one matches. Click a rule to change it beside the table, or Ctrl+click several to turn them on or off or delete them.
- **Extensions on computers.** In a wide window, repos and updates are beside your installed extensions, which can be searched.
- **Keyboard on computers.** Page Up, Page Down, Home and End scroll any page, Escape goes back, the menu key opens an item's menu, and Tab moves between the sidebar and the page.
- **Window size.** On computers Hon opens at the size you left it, maximized or not.
- **Sharper large covers.** The Library's big covers and the title page use a larger picture when the source has one, or else MangaBaka's. Settings › Title page › Large cover pictures keeps to the source's.
- **Reading progress on covers.** The line under a title says how many chapters are left.
- **Sync between devices.** Link them in Settings › Sync with a QR code, no account needed. Your library, reading progress, filters, searches and extensions stay the same on all, encrypted. Sign-ins stay on each. On the same Wi-Fi it needs no internet.
- **Full backup.** Settings › Backup and reset saves your library, history, settings, filters and extensions in one file, without sign-ins. Import it on another device: add it to what's there, or replace it and go back if you change your mind.
- **Automatic backups.** Hon can save a full backup every day or week to a folder you pick, and keeps the last five. It's off until you turn it on in Settings › Backup and reset.
- **Import your library from Mihon.** Settings › Backup and reset › Import from Mihon reads a backup made there: titles, categories and read chapters. Hon then finds each title on your sources. For 7 days, Undo takes it all back.
- **Earlier versions.** Importing a library or settings, undoing an import, or resetting everything keeps what you had. Go back to it in Settings › Backup and reset.
- **Migrate library.** Library › More › Migrate library finds a better copy of each title, or another source when the old one is gone. You compare both copies before anything moves, and Undo puts everything back.
- **Catalogue in Browse.** Find manga, manhwa and manhua by what's trending, top rated, recently updated or new. Tap a title and Hon finds its best copy on your sources.
- **Catalogue tabs.** Filter by genre, tag, author or year and keep the result as a tab. The data comes from [MangaBaka](https://mangabaka.org) and [MangaUpdates](https://www.mangaupdates.com).
- **Import your own comics.** Library › More › Import files… or Import a folder… reads CBZ, ZIP and folders of images, and groups chapters into series. Your files aren't changed.
- **Read a folder without copying it.** Import a folder… can leave your files where they are, for a big collection on another drive or an SD card. New chapters join by themselves, and nothing is lost while it's unplugged. Hon never changes those files.
- **The next chapter follows the last page.** Keep scrolling or turning pages to go on reading. The colors of one page flow into the next, and the chapter's name shows for a moment. Settings › Reader turns either off.
- **Chapters reopen where you left off.** In continuous scroll that's the exact spot, even halfway down a long page.
- **Library folder on Android.** Keep it in a Hon folder that file apps can open, in a folder you pick (also on an SD card), or inside the app. Moving it shows the titles done and the time left.
- **Adult content: Show, Blur or Hide.** New installs ask. Change it in Filters › Adult content.
- **Filters in Updates and History.** Your filters can hide, blur or dim titles there too. Turn it on in Filters.
- **Search by other names.** Best versions also looks for a title under its English, romanized and local names.
- **Go back after an extension update.** Hon keeps the version you had before. If an update breaks something, go back on the extension's page. Hon asks before a big update, even when updates install by themselves.
- **Turn the page while zoomed in.** At the edge of a zoomed page, one more swipe turns it, and the next page keeps the zoom. Settings › Reader › Keep the zoom on the next page turns that off.
- **Back to where you were.** After you drag the page slider, a button beside it returns to the page you left. A look at the last page no longer marks the chapter as read.
- **New chapters at the end.** Near the end of the last chapter, Hon asks its site for a new one and reads on into it. If there is none, it says you're up to date. Settings › Reader › Look for new chapters at the end turns this off.
- **Missing chapters while reading.** When you read on from chapter 12 into 15, the reader says that 13 and 14 are missing.
- **Titles that couldn't be checked.** Updates says when a check for new chapters got no answer for some titles. Tap it to see which, why and since when, to try again, or to find another source for them.
- **Quitting during downloads.** On computers, Hon asks before it closes while downloads aren't finished. Settings › Downloads › Ask before quitting during downloads turns this off.
- **Undo after deleting.** Saved titles and chapters you delete can be brought back for a few seconds.
- **Reader settings on computers.** A button in the reader's bar opens them over the page, so you see each change as you make it.
- **Shift pages by one.** When two pages that belong together are shown apart, Pages › Shift pages by one puts them side by side. The title keeps it. On computers the S key does the same. The menu now has One page and Two pages by name.
- **Share a page.** On phones and tablets, hold a page and tap Share… to send its picture to another app.
- **Time and battery while reading.** Settings › Reader › Always show time and battery puts them at the bottom of the page. A computer without a battery shows the time.
- **Private reading.** The eye button in History keeps what you read, search and open out of History and the recent lists until Hon closes. What you add or mark as read yourself still counts.
- **Page look.** While reading, trim a scan's empty borders, or show its pages gray or inverted. Each title keeps its own. Dim pages and warm their colors for all of them.
- **The next chapters always ready.** Hon can download the next 1 to 10 chapters while you read a title in your library, and delete them once you've read them. It's off until you pick a number in Settings › Downloads.
- **Automatic downloads for one title.** The library button on a title's page can always or never download its new chapters, whatever its category does.
- **Quick browsing of long chapter lists.** From 100 chapters, scroll a little and pull the handle at the list's edge to go through the whole series, or tap it to type a number. On computers, you can also middle-click and move the mouse.

### Changed
- **A faster mouse wheel.** On computers, lists scroll smoothly, and faster the faster you turn it. Change it in Settings › Appearance › Mouse wheel speed.
- **Quieter covers.** The language shows only where it isn't the one most of your library is in, and downloaded titles are marked only outside the Library. Settings › Cover grid can show them everywhere.
- **Calmer bottom bar.** The section you're in is marked in gray. Settings › Appearance › Accent color on the bottom bar brings the color back.
- **The reader takes the color of the cover.** Its bars and panels match the title's page. Turn it off in Settings › Reader › Bars in the color of the cover.
- **One kind of menu on computers.** Every list of choices opens at once under what you clicked, and never covers it. One click switches from a menu to another, and the arrow keys and letters work in it.
- **The reader's bars go when you read on.** Scroll, turn a page or press a key and they get out of the way. Tap the page to bring them back. Settings › Reader › Hide the bars when you read on turns this off.
- **Reader settings for this title.** They start with the reading mode of what you're reading, and leave out what does nothing in that mode. On phones they and the chapters cover less of the page, and can be pulled taller.
- **Automatic downloads wait for Wi-Fi on Android.** New chapters and favorites Hon downloads by itself wait while you're on mobile data. Download now in their menu starts one anyway, and Settings › Downloads can let them all use mobile data.
- **One row per series in Updates.** New chapters of a series found the same day share a row: “Chapters 91–100”. Tap it to read the first unread one, or the arrow to see each. Turn it off in Settings › Library.
- **Manga opens right to left.** Hon goes by the title's kind. If you had changed Reading mode, manga keeps it. Change it for one title in the reader, or for all in Settings › Reader › Reading mode for manga.
- **Wide drawings at full width.** In continuous scroll with narrower pages, a drawing across two pages now fills the screen's width. Turn it off in Settings › Reader › Wide drawings use the full width.
- **Page fit and Two pages for each title.** What you pick in the reader stays with that title, as Reading mode does. Settings › Reader holds what the others open with. In continuous scroll, where neither does anything, both buttons are gone.
- **Library filters beside your covers.** On computers, filter, sort and display open in a panel at the side, so you see the covers change as you pick. Clicking a cover brings the title back.
- **Animations follow the system.** When your system is set to reduce motion, Hon does too. Settings › Appearance › Animations can still turn them on or off; if you had them off, they stay off.
- **Cover size.** Three covers across on a phone, four to seven on a tablet or PC. On a phone you can pick 2, 3 or 4 in Settings › Cover grid.
- **New title pages.** A large cover on top, colors taken from it, and tabs for chapters, details and similar titles.
- **Read and unread chapters look different.** Unread ones have a dot, read ones are dimmer, and the page you reached is in color.
- **Best versions.** Bigger covers, a row per language, and copies compared side by side in columns. You choose what counts as best: most chapters, newest or largest pages.
- **Downloads are CBZ files.** One file per chapter or gallery, which other readers open too. Folders you already have stay as they are; Settings › Downloads › Save as changes it back.
- **Search finds titles with typos.** The closest match comes first, also when you type only part of the name.
- **Faster with big libraries.** Covers show as soon as Hon opens, History opens at once, and Hon uses less memory. The first start after this update takes longer.
- **Shorter settings pages.** The most used settings come first, the rest are under More options. Gallery grid is now Cover grid, and Gallery page is Title page.
- **Library covers stay.** Once a cover has loaded, Hon keeps it while the title is in your library, so it also shows offline or when the site refuses your VPN.
- **Smoother zoom.** Double-tap zooms in and out gradually in every reading mode, and the reader's bars come up sooner after a tap.
- **Easier Backup and reset page.** Your library and your settings each have a card that says what's in them, with Export and Import side by side.
- **Dates.** “3 weeks ago” instead of a number of days.
- **Extension checks.** They say “Blocked” when a site refuses your network, as many do with VPNs. A source that takes too long says what it was waiting for.
- **Font on Linux.** Hon uses your desktop's font.
- **Menus on computers open at once.** Right-click menus and the ones on buttons no longer unfold.
- **Selecting on computers.** What you can do with the titles or chapters selected is in a small bar over the bottom of the list, so the list no longer moves down.
- **New installs follow your device's theme.** Light or dark, as the rest of your phone or computer. If you already use Hon, it stays as it is; Settings › Appearance › Theme changes it.
- **The More tab keeps its name.** It no longer turns into Settings or Downloads while you're there.
- **Browse from an empty Library.** With nothing in it yet, a button leads to Browse, above the ones for importing.
- **Smooth auto-advance.** In continuous mode the reader scrolls steadily instead of jumping. Settings › Reader › More options brings the jumps back.
- **Tidier empty library.** Browse is the one big button, and the imports are a list under it.
- **New first start.** Language, adult content and the library's folder are asked one after another in the whole window, and Back returns to the question before. Changing the library's folder looks the same.

### Removed
- **Nine technical settings.** Hon now decides these itself: how many searches, checks and pages run at once, retries, and a few like them.

### Fixed
- On Linux, Hon gives memory back once a search or a chapter is done.
- On Linux, browser checks out of sight take about half as much memory.
- On Linux, a site's browser check out of sight is done about ten seconds sooner.
- A site whose browser check wants a person is no longer tried out of sight on every search. Hon says so at once, and tries again after half an hour or once you've passed it.
- On Android, a browser check you passed now also counts for the pages Hon opens out of sight. Some sites kept asking for it again, or gave only a chapter's first pages.
- After an extension is fixed, chapters you opened before show the right pages too, and downloading them no longer saves the wrong ones.
- A title's page has its cover's colors as it opens: also right after Hon starts, or when it's opened while its list still scrolled or a search goes on. Before any cover is in, it waits without a color instead of showing the app's accent first.
- In continuous reading, pages you already read are there at once when you scroll back, and long ones no longer load again when you scroll fast.
- A very quick flick turns the page.
- Until you've searched something, Search starts with all sources, not the first one in the list.
- A very tall page used as a cover is no longer squashed.
- The bar at the bottom no longer shakes as it comes back at the end of a page.
- “Use it empty”, for a library whose folder is gone, could leave the library empty and still “Not connected”.
- Waits and time limits no longer run over by seconds while many sources are answering.
- Very tall pages stay sharp. Phones shrank a page too tall for their graphics chip, and blurred it.

- Retry on a page whose file couldn't be read shows it once the file is back.
- Your place in a chapter is the last page that showed, not one you passed before it loaded.
- With two pages side by side they touch in the middle, without a gap in a wide window.
- A browser check passed for a site without HTTPS is no longer asked for again and again.
- A title no longer has one cover in the Library's list and another where it's drawn large.
- In a computer's menus the highlight goes when the pointer leaves, and rows no longer keep space for icons they don't have.
- Downloading a chapter you've just read online uses the pages Hon already has instead of fetching them from the site again.
- When a site stops working in Hon, Hon looks for a newer version of its extension right away instead of at the next check.
- Checking for new versions of extensions downloads much less: a repo's list is only fetched again when it changed.
- When a page can't be loaded, the reader and Downloads say why in words, such as “gone from the site” or “the site has trouble, try again later”, not only an error number.
- Android ending Hon's work in the background no longer fails the chapter being downloaded: it waits and goes on from the same page.
- Chapters no longer fail one by one when a site wants a browser check or a sign-in. They wait together in Downloads, which says what the site needs, and go on once you've done it.
- Searching every source is faster: sites that need a browser check, or that failed last time, no longer hold up the others.
- Best versions shows its first answers sooner, and scrolling stays smoother while a search is still going: it opens the most likely copies first.
- Loading rings no longer make the phone draw the whole screen over and over, so lists scroll more smoothly while something loads.
- On Android, searching again no longer waits several seconds for many sites on some networks.
- Several browser checks at once no longer fail each other, and Hon says a site wants a person only when it does.
- When a site wants you to pass its check before a chapter, the reader now has a button to open it, not only Retry.
- When a site's browser check wants a person, Hon says so within seconds instead of after half a minute.
- On Android, a site's browser check no longer fails when Hon passed one on the same site a moment before.
- On Android, the reader no longer stutters while tall pages in the AVIF format load.
- Screen readers find the list of sections on tablets and computers.
- The menu of a section, and of a tab in Browse, opens with a right-click on tablets too, not only by holding it.
- A series waiting in Downloads keeps its place when its chapters are listed, instead of sending them to the end.
- In Spanish, the space bar turns pages in the reader, and shortcuts with Shift work.
- When Hon can't start, it says why instead of staying blank, with buttons to try again, open its data folder or copy the details.
- A favorite whose files you deleted no longer comes back by itself with “Download new favorites on start”. To get those again, turn on Download deleted favorites again in Settings › Downloads.
- Searches in the Library, History, Settings, Filters and your lists of sources and extensions no longer need accents: “pagina” finds “Página”. The Library sorts “Águila” under A.
- A saved chapter that its site no longer lists stays at its number, instead of going after the last chapter.
- One chapter with a wrong number, like 6235 after 640, no longer makes Hon report thousands of missing chapters.
- A source that is down no longer keeps the check for new chapters running: after three titles in a row fail, Hon leaves its others for the next check.
- A check for new chapters without internet no longer counts as done: Updates says that no source answered, and Hon tries again within half an hour. Checking one category no longer puts off the check of the whole library.
- With thousands of filter rules, Browse, searches and the Library no longer freeze while titles are checked against them, and on phones the Filters page no longer freezes either.
- On Android, volume buttons set to turn pages do so right away, and still do after leaving Hon and coming back: before, they changed the volume until something was typed. Keyboards had the same problem.
- Holding a key or a volume button to turn pages stops at the chapter's end instead of running through the next chapter and marking it read.
- On a computer, turning the page while zoomed in no longer leaves the mouse wheel and swipes without effect.
- Turning back quickly in the reader no longer flashes black: the pages before are kept ready too, not only the ones ahead.
- One slow site no longer holds up a whole search: the others go on, and its results join when they come.
- Downloads fetch a page again when it arrives cut off, instead of saving half a picture. If the site itself only has half, the download says which page.
- When the disk is full, downloads pause once and say so, instead of failing one after another. The pages already saved stay.
- Reading right to left, a tap on the left side goes on and one on the right goes back. Sides you had swapped yourself stay as they are, and Settings › Reader turns this off.
- When a page is bigger than the screen, Next and the mouse wheel show the rest of it before turning it. Settings › Reader turns this off.
- With two pages side by side, a drawing across two pages is shown alone and whole, and the pages after it pair up correctly.
- A look back at a chapter you had already read no longer changes where Continue goes.
- Comics you import that are marked right to left in their file open that way.
- Chapters you read stay read when a site lists them again under new addresses, and they no longer count as new.
- Updates no longer lists a whole series as new when its site adds another upload or language of chapters it already had. The list, its count, the notices and automatic downloads all follow each title's chapter filter, and the copies listed before are taken out.
- Chapters you read or downloaded stay so when the site adds another copy of them, and Continue stays at your page. Before, the newer copy could take their place as unread. Updates goes by the copy you read, too.
- A check says how many new chapters it found also when Updates is full, instead of “No new chapters”.
- Loading a very thin page no longer squeezes text over the pages around it.
- Searching all sources no longer stutters as results come in, and neither does a title you open meanwhile. The search goes on slowly until you're back at its results.
- Hon opens much sooner with many extensions installed.
- Covers no longer have a thin line around them, or a light one along the bottom.
- Covers no longer go blank after reading, and the ones on screen load first, even after a fast scroll.
- A cover that failed to load is tried again instead of staying broken.
- Opening a chapter again goes straight to the right place, with no squeezed pages or black screen.
- A chapter counts as read when you reach its end, also when its last images are short or shown together.
- Zooming in a continuous strip keeps your place, and a double-tap brings a zoomed-out strip back to normal size.
- A long word in a title no longer breaks in the middle on covers and in lists: the title is drawn a little smaller.
- Retry on a page that failed really asks the site again.
- When a site refuses your network, as many do with VPNs, the title's page and the reader say so.
- A page or cover that arrives very slowly no longer blocks a download or the reader for hours.
- Sources no longer fail when you come back to Hon after a while in another app.
- On Android, sites that need a hidden browser check no longer make Hon stutter or close.
- Moving a title to another source keeps when you last read it.
- Deleting one of your own comics takes it out of the Library too, and a deleted title leaves nothing behind.
- Best versions no longer splits a title in two, shows it twice or mixes up different works with the same name.
- Best versions counts chapters correctly when a source has them in several languages, or gives one a wrong number.
- Your filters always apply in Best versions, Compare sources and Better sources.
- Covers follow your chosen layout in searches and Similar titles too.
- Updating many extensions gives one message at the end instead of a minute of them.
- Extensions taken out of their repo are easy to find and uninstall.
- Words are no longer split across two lines with large or bold text.
- Long tags no longer run off the screen.
- Settings pages open at their top.
- The rows in Settings › About line up on phones.
- The highlight of a pressed tab or category is centered on its name.
- Screen readers keep their place in Library and Downloads.
- When a server asks Hon to wait a long time, the page says how long, and its downloads go on by themselves after that while other sites' carry on.
- A page, cover or download no longer hangs forever when a site sends Hon to another address and never finishes doing so.
- A title whose source isn't installed offers to find it on another one, instead of a Read button that does nothing.
- After moving a title to another source, Continue no longer opens a chapter you had finished.
- On Android, files another app has just saved can be imported; some were read as empty.
- Choosing the wrong file in Import settings no longer resets your settings.
- Hon no longer freezes while it waits for a slow drive, such as an external one that has to wake up first.
- With a page file template that has the title in it, a very long title no longer gives several pages the same name.
- Chapters with very long names keep their number in the file name, and two with the same name are both saved.
- Titles that start with a dot, like .hack//SIGN, no longer go into a folder that file managers hide.
- New chapters of a series go to the folder it already has, also after its site renames it or you change the folder template.
- The library no longer looks empty when its drive is unplugged: its titles stay, Hon says it isn't connected, and downloads wait and go on once it's back.
- Long downloads on Android no longer stop after six hours.
- A connection lost while Hon was in the background shows as a network problem, not as a system error.
- A zoomed strip no longer drifts sideways while you scroll it.
- Checking an extension now notices a search that ignores what you type, and no longer fails over a few titles that have no chapters yet.
- On computers, Downloads always says why nothing starts: the library's drive isn't connected, the disk is full or downloads are paused.

### Security
- On Android, the page an extension uses while you're signed in to its site keeps its cookies to itself, so no other extension can read them.
- In Spanish, the headings over a title's genres, authors and themes are translated.

### Internal
- A checkup also fails when most of a list has one name, or when titles open under another name than the one listed. An automated one can look closer (`known` in its request): it keeps small pictures of two titles and compares chapters, page counts and pages with what a person found right (`lib/extensions/checkup_look.dart`).
- On Linux, hidden pages for browser checks load images, as `WebPages.hidden` says they do: without them Cloudflare's check waited some 10 s. `BrowserChecks.personFor` is how long a site that asked for a person isn't tried out of sight.
- On Linux, glibc's mmap threshold is fixed at 256 KB and `malloc_trim` runs once Hon is quiet after work (`linux/runner/memory.cc`).
- On Linux, web pages' JavaScript engine is told the computer has 1 GB (`JSC_forceRAMSize`), so it cleans up sooner.
- On Android, covers are kept without the smaller versions Flutter makes of every picture (`lib/core/plain_picture.dart`), which nearly doubled the graphics memory each one took. Those that come in while a page scrolls are decoded at 256×384 at most (`BoxImage.light`), and those in sight in full once it rests (`CoverImage`).
- PNG covers over two million pixels are shrunk while their rows are read (`shrinkPng` in `page_codec`) instead of by Flutter, which unpacks a PNG whole into graphics memory first: 100 MB and more for a 4300×6100 one, and a stutter.
- On Android, a hidden page's renderer process ends with the page. WebView kept one for each browser check until the last was done, so a search with many checks could take most of a phone's memory.
- Extensions' scripts are kept in UTF-8 between starts and go to QuickJS as they are (`JsWorker.spawnUtf8`): half the memory, and no text made and encoded again for each start.
- Pages drawn taller than the graphics chip holds are decoded by `page_codec` (now also `zune-jpeg` and `png`) into pieces that are passed around as one picture, `PiecedImage`. One it can't read, or with a color profile of its own, is decoded by Flutter as before.
- Extensions: `host.browser.check` takes `person: true` for a check only a tap passes, and `plainBrowser` in the manifest leaves an app's marks out of its pages' User-Agent on Android. `__Host-` and `__Secure-` cookies now reach hidden pages there.
- Extensions can give pages that are encrypted (`seal`), described at the end of their own file (`tail`), mirrored in pieces, or addressed right before the download (`later`). `packages/page_codec` (Rust, libwebp) opens them; WebP pages are put together while they're decoded.
- GitHub runs the tests on several machines at once, so its checks finish sooner.
- The library and the reading history are in `hon.db` instead of `library.json` and `history.json`. Both are brought in once and left as they were, so an older Hon still opens them; changes it makes come in again at the next start. New categories get ids that can't clash with an older Hon's.
- When each site's browser check passed is saved in `browser-checks.json` instead of `extensions.json`. The times in an older `extensions.json` move over; an older Hon just doesn't show them.
- Extensions can say they are for adults only with `adult` in their manifest, and list every name a title goes by, with its language, as `altTitles`.
- The settings removed, now always at their default: All sources: how many search at once, Recent searches to keep, Titles to compare, Results per source to open, Sources checked at once, Fill CBZ downloads in the cache, Pages at once per download, Retries per page, and Find every favorite before downloading.
- Hon builds on Linux distributions with a Pango older than 1.56, such as Ubuntu 24.04 and Debian 12.
- The library's scan is its own module (`library_scan.dart`): it reads in parallel and returns only what changed. What it read is kept in an index in the cache (`library_index.dart`), made anew whenever it's missing or damaged. `library.dart` is split into the library, its items and reading pages.
- `LibraryWrites` (`lib/core/library_writes.dart`) is the one way to write in the library's folder: downloads, imports, deleting and saved covers take turns with each other and with a change of the folder, names are one write's at a time, and what a crash cuts off is dropped on the next start.
- `PageCheck` (`lib/core/page_check.dart`) measures a copy's pages and `imageSize` (`lib/core/image_size.dart`) reads a picture's size from its first bytes, AVIF included; `Net.getStart` and `TransportResponse.readStart` fetch only those. `Source.pageSize` lets a source whose pages come scrambled or encrypted say their real size. `VersionRanking` is the one order copies are ranked in, and `CopyInfo`/`CopyLine` (`lib/ui/best_versions.dart`) draw a copy on all four screens that compare them.
- `HiddenPage.watch`: a page that reports what changed on it (Android's, from its own process) instead of being asked every tick; `BrowserChecks` asks the others. Strings over 64 KB between Hon and the pages' process go through a file in the cache, since Binder refuses a message over 1 MB. `host.browser.run` refuses an answer over 16 MB. When the pages' renderer ends, their calls fail and the process stays, instead of the process crashing. `integration_test/hidden_pages_android_test.dart` runs on the Android emulator in CI.

- Text that sizes a layout is measured through `measureText`, as `Text` draws it (bold text included); the UI audit tours a bold, large-text layout and flags any word broken across lines.
- `TitlePage` (`lib/ui/title_page.dart`) is both title pages' layout; `CoverColors` (`lib/core/cover_colors.dart`) picks a cover's colour on another isolate and keeps it by the cover's address.
- `Pool(newestFirst: true)` starts the jobs asked for last first, those asked for in one go (one frame's covers) in their own order. Covers are drawn through `CoverImage`; `ImageCacheDisk` tries through `Retry` (`tries:`/`attempt:` let a caller try again itself), and a cover tries again outside `App.covers`. `BoxImage` compares by value. `Net.get`/`send` and `ImageCacheDisk.get` take a `Stop` instead of a `wanted` callback: at the gate any stop drops the request; once sent, `Stop.dropped` (removed or gone, not paused) cancels the wait for the answer and the body's read. `TransportResponse.cancel()` lets a body go unread. `NotWanted` is gone (`Stopped`). `App.covers`, a pool of three, runs every cover's download and decode (`AppImage.url`, through `BoxImage` too); reader pages keep their own preloading.
- Integration and end-to-end tests. `test/support/fake_site.dart` is a made-up manga site on 127.0.0.1 with an unsigned repo serving a real extension for it. `test/integration/` runs the app's parts together against it with no screens: installing from the repo, searching, a series downloaded as CBZs and checked on disk, reading kept over a restart, a refused page, a page that never comes, a download removed or paused mid-page, and an update from the repo. `integration_test/journey_test.dart` builds Hon and uses it only through its screens: a first start through to reading a downloaded chapter and the same after a restart with the site gone, a filter added and deleted, and a refused search retried. `tool/e2e.sh` runs it on Linux under a virtual display, or with `--android` on an emulator (never a phone), as "Hon E2E" (`io.reader.hon.e2e`, `HON_E2E=true`), beside Hon and Hon Test. CI runs it on Linux for every change (`checks.yml`, `e2e`) and on an emulator for `main`, `test-builds` and tags (`e2e-android.yml`). `main.dart`'s start after the files are read is `startHon`, which the end-to-end tests call with an app on a folder of their own.
- `SearchSession` (`lib/core/search_session.dart`) runs an all-sources search: the searches, each answer filtered once when it comes in, and a part per source told in batches (`batch`, 100 ms); the results screen's rows each watch their own. It replaces `SourceSearch`. It also works out Best versions into one `BestRow` per row, each its own part: a source's copies (series pages, the filter, `OtherNames.update`) only when that source changes, the grouping and the shown rows once per batch; `BestVersions` is a sliver that only draws them. `CopyLoader.withSeriesPages`, `OtherNames.offer` and the caches that kept rebuilds cheap (`CopyLoader.compare`'s, `OtherNames`' misses, `VersionGrouping`'s same-results check) are gone. `OtherNames` keeps an index from title key to copies, so a name learned looks up only the copies that carry it. `CompareSession` (`lib/core/compare_session.dart`) does the same for Compare sources, and `BetterSources` checks Better sources' titles one at a time on it; `Copies.groupWith` is gone. `CopyLoader.load` takes a `Stop`. `CopyFacts.of` and `chapterLanguages`' cache are gone: the sessions keep each copy's facts, and `CopyLoader` each copy's chapter languages. `test/architecture_test.dart` refuses `CopyLoader`, `OtherNames`, `VersionGrouping` and grouping in `lib/ui`, and a `build` that makes or starts a session.
- An extension's long answers are read on an isolate of their own (`AnswerReader`, `Extension.readLong`), with their chapters made there. `SearchSession.covered` starts little while another page covers the results. Dates in `toISOString`'s form and chapters listed in order are read without `DateTime.tryParse` and sorting.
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
- `LinkedFolders` (`lib/core/linked_folders.dart`) reads titles where they are: `walkFolder` lists folders on four isolates and opens only a title's first archive; what was read is kept in `library-index.db`, which titles there are in `hon.db` (`linked_folders`, `linked_titles`: schema 5). A later look skips folders whose file names are the same.
- The library's chapter lists live in hon.db (`chapters`); each title's unread count, chapter count and languages are worked out on the database's isolate and kept (`summary`), marked stale in the same transaction as a reading or chapter list that changes them. `RawJson` is gone.
- A Retry-After is kept as sent, a day at most. `SiteLimits.patience` (5 min) is the longest one a request waits out: past it the request fails with `SiteWait` without being sent (`AskedToWait` from `Net`, code `limit` for an extension's `host.fetch`), and `Source.asksToWaitUntil` says until when.
- `Source.heldBack` tells how long a source's own rate limits held Hon's requests back, and `Stop.within(held:)` leaves that out of a limit, up to as long again: Hon's queue isn't the site's slowness. Checkup reports mark a checkup that isn't over as `unfinished`.
- `MihonBackup` (`lib/core/mihon_backup.dart`) reads a `.tachibk`, and `App.importMihon` adds it in one transaction with a record in `hon.db`'s `meta` that its undo reads, also after a restart or once titles moved on. The schema stays at 4.
- `pickFile` (`lib/platform/pick_files.dart`) is the one way to pick a single file: on Android it reads to the end, since the size other apps state can be 0.
- Files are read and written through `lib/core/disk.dart` or async calls: `readIntoSync`, `writeFromSync` and what is built on them stop every isolate while they wait for the disk. `test/architecture_test.dart` refuses them.
- The UI audit has a file per layout (`test/ui_audit/`), so layouts run side by side, and `tool/ui_check.sh` audits a few pages in four layouts while a screen is being changed.

## [1.4.1] - 2026-12-17

### Changed
- **Scrollbars on desktop.** They're hidden, also while scrolling. Settings › Appearance › Scrollbars shows them.

### Fixed
- On desktop, Settings and Extensions look as they did in 1.3.0 again, instead of like the phone's.

### Internal
- `tool/build_release.sh` builds with Cargo's home inside its neutral folder, so the HTML parser library no longer keeps the builder's home folder in its paths and passes the release scan.

## [1.4.0] - 2026-12-17

### Added
- **Background downloads on Android.** They go on with the screen off or another app open, and a notice says how many are left.
- **New chapter notices on Android.** Hon can check your library in the background and tell you what's new. Turn it on in Settings › Library › Notify about new chapters.
- **Add a site yourself.** Extensions › Add › Add a site… works for sites built on a theme your repos have, such as Madara or MangaThemesia. Enter its address and name, and Hon checks that it works.
- **Change a site's address.** When such a site moves, edit its address on its page.
- **Zoom buttons on desktop.** They're in the reader's toolbar. Settings › Reader hides them.

### Changed
- **New look for Settings.** On Android each row is its own tile, with new icons. The iOS style keeps Apple's lists.
- **Floating bottom bar.** It lies over the page and folds away as you scroll.
- **Faster checks for new chapters.** Where a site can list what's new, Hon asks only about those series.
- **Faster sources.** Pages from sites are read quicker, and long chapter lists show their newest chapters first.
- **Reading goes before downloads.** When a site limits requests, the page you're reading is fetched first, and Hon says when it's waiting.
- **Less memory in the reader.** Large pages and spreads take a fraction of what they did.
- **Smoother lists while downloading.** They no longer slow down when many chapters download.
- **Extension checks.** They run several at a time, go on with the screen off, and don't fail over one broken title.
- **Sorting by Last read.** Marking chapters read, or hiding a series from History, no longer moves it up.

### Fixed
- A chapter you finished stays read when you open it again.
- If something can't be saved, Hon says so, keeps what you did and tries again by itself.
- A damaged file no longer means starting over: Hon opens its last good copy and tells you.
- When sign-ins can't be read from your system's keyring, Hon says so instead of overwriting them.
- Searching all sources no longer runs phones with little memory out of it.
- Swiping quickly between library categories works, without skipping a swipe.
- Reading, saving and sorting no longer pause Hon with a big library or a long history.
- Reading stays smooth while a search is still going.
- Changing chapters no longer waits for pages of the last one.
- Pages no longer show up in the wrong place in a chapter you read before.
- Tall webtoon pages in the AVIF format show on every phone, and no longer hold up scrolling.
- Cancelled downloads stay cancelled, and never bring back a folder you deleted.
- A failed download page is tried again at a gentler pace, and pausing works at once.
- One download with unreadable details no longer makes the whole library look empty.
- Exporting on Android and iOS lets you choose where the file goes.
- Update all asks about updates that need your OK instead of skipping them.
- Chapter dates and covers are back on several sites, such as MangaFreak and Mangabat.
- The first web page or sign-in no longer freezes Hon for a moment on Android.
- On Android 14 and older, the page reaches behind the navigation bar.
- The “downloads left” notice shows on Android 13 and later.
- In the iOS style, tab names stay inside the bar at the largest text sizes, and red buttons are easier to read.
- The search bar on Browse turns on and off at once, without a restart.

### Security
- An extension only updates from the repo you got it from.
- Hon asks first when an update would let an extension reach new sites or your sign-in.
- Replacing an extension with one from elsewhere asks first and removes its sign-in and saved data.
- One repo can no longer change the sites or themes you installed from another.
- Broken or hostile servers can no longer fill up Hon's memory, or slip in an unprotected repo.
- On Android, Hon connects through a newer version of Chrome's network code, with its security fixes.

### Internal
- Extensions can use more page selectors, such as `:has()`, `:is()`, `:where()` and `:nth-of-type()`; one that needs them lists `selectors4` in `manifest.requires`.
- Extensions can mark a rate limit `images: true` where the site documents that its limit covers page images too: Hon's own page images, covers and downloads then share that limit with the extension's requests (`imageLimits` in `manifest.requires`).
- Sources' pages are parsed in native code (Rust) instead of Dart. Sites on the same theme share one copy of its code, updated once for all of them.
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
- **Swiping back on Android.** The page no longer shrinks under your finger. Settings › Appearance has the old way.
- **Hon asks before downloading an update.** Until now it only asked before installing one.
- **Update page.** The download button and its progress are beside the version.
- **Repos come first in Extensions.** They're above the installed extensions.
- **Bigger touch targets.** Search's buttons on phones, chips and tags have more room.

### Fixed
- Swiping between library categories is smooth, even with a thousand titles.
- Hon no longer feels slow for the first half minute with a big library.
- Hundreds of downloaded series are found in about two seconds at start, instead of over a minute.
- Reading no longer pauses while History saves, and History opens at once.
- Selecting many titles, searching the library and changing its sort no longer stutter.
- Checking for new chapters no longer slows the library down.

### Internal
- `history.json` keeps a series' details once, on its first entry; older versions of Hon show the other chapters of a series without a title in History. Big `library.json` and `history.json` files are read and written on another isolate.
- The library scan runs on another isolate and reuses what didn't change (folders and `info.json` compared by date and size); big saves are joined and encoded on another isolate.
- Hon Test takes a `library.json`/`history.json` pushed to `files/seed/` at its next start (an empty `files/seed/restore` puts its own back), and `HON_FRAMES` logs each frame's vsync time.

## [1.2.0] - 2026-12-10

### Added
- **Best versions.** Searching all sources shows the copy of each title with the most chapters in your languages, with the others one tap away.
- **Choose what counts as best.** Most chapters, latest update or sharpest pages, and which sources you prefer, in Settings › Search.
- **Compare sources.** In a title's menu, it moves the title to another source and keeps its categories and reading progress. Undo puts it back.
- **Better sources.** Select titles in the library to look for a better copy of each.

### Fixed
- Searching with many sources is smoother, and results come sooner.
- A repo with hundreds of extensions scrolls smoothly.
- “Install all” goes on with the rest when one extension fails, and says why.
- Installing many extensions at once no longer stutters.
- Hon no longer uses more and more memory over time on Android.

### Internal
- Hon Test (`tool/test_apk.sh`) records where it lags, on the phone only (`lib/core/telemetry.dart`; `tool/telemetry.sh` pulls and summarises it), and can be CPU-profiled with its Dart functions named (`tool/profile_phone.sh`).

## [1.1.0] - 2026-12-10

### Changed
- **iOS style.** Bars, buttons, menus, sheets and sliders now look and move like Apple's.
- **Reader in the iOS style.** Its controls float over the page on frosted glass. Settings › Appearance › Frosted bars turns the frost off.
- **Tablets.** Extensions, Settings, Filters and chapter lists are centered on the page.

### Fixed
- Continuous scroll zooms out too: pinch, or hold Ctrl and use the mouse wheel.
- Zoom from the keyboard with Ctrl and +, - or 0.
- A cover that a site cuts in two shows as one page more often.
- Names in the tab bar and the reader's tools no longer get cut off or run together.
- Opening the search no longer flashes over the other buttons.
- Long series scroll smoothly in the iOS style.
- “Page 1 of 4” is easy to read over light pages.
- Extension checks no longer fail when a site has lost a title's first chapter.

### Internal
- Built with Flutter 3.50.2 (fixes a Windows crash when loading and drawing at once, and Linux rendering lockups), material_ui 1.13.0, image 4.13.1, Android Gradle Plugin 9.5.3, Kotlin 2.5.0 and Gradle 9.9.3; CI on the Node 24 versions of GitHub’s actions.
- Extension engine: `NetConfig.rateLimited: false` (and `Extensions.rateLimited`) skips the sites’ rate limits, for checkups replayed from recordings, which reach no site.
- `tool/test_apk.sh` builds “Hon Test” (`io.reader.hon.test`, `HON_TEST_APP`), which installs beside Hon with its own data and never updates itself, to try builds on a phone without touching the Hon on it.

## [1.0.1] - 2026-12-09

### Changed
- **More sites work on iPhone, iPad and Mac.** Hon connects through Apple's own network code, so sites that refused it let it in.

### Fixed
- On iPhone and iPad, KuManga's chapters open again.

## [1.0.0] - 2026-12-08

### Added
- **First release.** A reader for manga, manhwa and comics on Android, iOS, Linux, macOS and Windows.
- **Library.** Plain folders and CBZ files on your device, with categories, History and Updates for new chapters.
- **Extensions.** Hon has no built-in sites. You add them from repos, with search, sign-in and downloads.
- **Reader.** Page by page, continuous scroll or long strips, with zoom in all of them.
- **Filters.** You write them, share them and turn them off. Hon comes with none.
- **English and Spanish.** Spanish for Latin America and for Spain.

[Unreleased]: https://github.com/mtgims/Hon/compare/v1.4.1...HEAD
[1.4.1]: https://github.com/mtgims/Hon/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/mtgims/Hon/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/mtgims/Hon/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/mtgims/Hon/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/mtgims/Hon/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/mtgims/Hon/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/mtgims/Hon/releases/tag/v1.0.0
