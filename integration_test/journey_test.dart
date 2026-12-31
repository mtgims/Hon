// Hon itself, built and running, driven only through its screens against a site on this machine:
//   tool/e2e.sh            (Linux, under a virtual display)
//   tool/e2e.sh --android  (an emulator; never a phone)
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:material_ui/material_ui.dart' show Axis, FilledButton, NavigationBar, NavigationDestination, PageView, ScrollPosition, Scrollable, ScrollableState, SizedBox, Slider, StatefulElement, Text, TextField, Tooltip;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/nearby.dart';
import 'package:hon/core/query.dart' show SearchQuery;
import 'package:hon/core/secrets.dart';
import 'package:hon/core/sync_keys.dart' show LinkCode;
import 'package:hon/core/work.dart' show Stop;
import 'package:hon/main.dart' show startHon;
import 'package:hon/platform/extension_home.dart';
import 'package:hon/platform/shared_storage.dart';
import 'package:hon/platform/pick_files.dart' show testPick, testPickFile;
import 'package:hon/ui/beside.dart' show PickedBody;
import 'package:hon/ui/gallery_card.dart' show GalleryCard;
import 'package:hon/ui/kit/kit.dart' show isDesktop;
import 'package:hon/ui/reader_screen.dart' show ReaderScreen;
import 'package:hon/ui/shell.dart' show Sidebar;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import '../test/support/fake_relay.dart';
import '../test/support/fake_site.dart';
import '../test/support/local_files.dart';
import '../test/support/mihon_file.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late FakeSite site;
  late Directory dir;
  setUp(() async {
    Nearby.home = () async => const [];
    site = await FakeSite.start();
    dir = await Directory.systemTemp.createTemp('hon_e2e');
  });
  tearDown(() async {
    await site.close();
    await dir.delete(recursive: true);
  });

  Future<App> launch(WidgetTester t) async {
    App.testCatalogue = site.catalogueFor;
    final a = await App.create(
        dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), extensionHome: openExtensionHome, storage: sharedStorage());
    await startHon(a);
    await t.pump();
    return a;
  }

  Future<void> quit(WidgetTester t, App a) async {
    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
  }

  Future<void> firstStart(WidgetTester t, {String adult = 'Show'}) async {
    await seen(t, find.text(tr('Language')));
    await tapOn(t, find.text(tr('Continue')));
    await seen(t, find.text(tr('Adult content')));
    await tapOn(t, find.text(tr(adult)));
    await tapOn(t, find.text(tr('Continue')));
    if (!Platform.isAndroid) return;
    // The other folders open a screen of Android's, out of a test's reach.
    await seen(t, find.text(tr('Where should Hon keep your library?')));
    await tapOn(t, find.text(tr('Inside the app')));
    await tapOn(t, find.text(tr('Continue')));
  }

  Future<void> search(WidgetTester t, String text) async {
    await section(t, tr('Browse'));
    final field = find.byType(TextField), opener = find.text(tr('Search {site}', {'site': FakeSite.extensionName}));
    await until(t, () => 'a search field', () => field.hitTestable().evaluate().isNotEmpty || opener.hitTestable().evaluate().isNotEmpty);
    if (field.hitTestable().evaluate().isEmpty) await tapOn(t, opener);
    await t.enterText(await seen(t, field), text);
    await t.testTextInput.receiveAction(TextInputAction.search);
  }

  for (final direct in [false, true]) {
    testWidgets('another device links with the code on the screen once Link is tapped, and each gets the other’s library, a filter and an extension${direct ? ', with no relay' : ''}', (t) async {
      final relay = await FakeRelay.start();
      addTearDown(relay.close);
      if (direct) Nearby.home = () async => const ['127.0.0.1'];
      final through = direct ? 'wifi' : 'relays';
      final a = await launch(t);
      await firstStart(t);
      a.settings
        ..set('sync.relays', relay.url)
        ..set('sync.through', through);
      a.shelf.add(Gallery(source: 'site', id: 'here', title: 'Here first', kind: 'series'));
      a.settings.rules = [BlRule(pattern: 'rain')];
      final other = await App.create(dataDir: p.join(dir.path, 'other'), libraryDir: p.join(dir.path, 'other', 'Library'), secrets: Secrets(null));
      addTearDown(() async {
        await other.flush();
        other.sync.dispose();
        await other.history.db.close();
      });
      other.settings
        ..set('sync.relays', relay.url)
        ..set('sync.through', through)
        ..set('sync.name', 'Tablet');
      other.shelf.add(Gallery(source: 'site', id: 'there', title: 'There first', kind: 'series'));
      final repo = await other.extensions.preview(site.repoUrl);
      other.extensions.addRepo(repo);
      await other.extensions.install(repo.extensions.single, repo);

      await section(t, tr('Settings'));
      await tapOn(t, find.text(tr('Sync')));
      await tapOn(t, find.text(tr('Show a code')));
      final code = find.byWidgetPredicate((w) => w is Text && LinkCode.parse(w.data ?? '') != null);
      await seen(t, code);
      final joined = other.sync.join(LinkCode.parse(t.widget<Text>(code).data!)!, Stop());
      await seen(t, find.text(tr('Link “{name}”?', {'name': 'Tablet'})));
      expect(other.sync.linked, isFalse);
      await tapOn(t, find.widgetWithText(FilledButton, tr('Link')));
      await joined;
      await seen(t, find.text('Tablet'));
      if (direct) await seen(t, find.textContaining('127.0.0.1'));
      await until(t, () => 'both libraries', () => a.shelf.entries.length == 2 && other.shelf.entries.length == 2);
      await until(t, () => 'the filter there', () => other.settings.rules.singleOrNull?.pattern == 'rain');
      await until(t, () => 'the extension here', () => a.extensions.installed.containsKey(FakeSite.extensionId));
      await section(t, tr('Library'));
      await seen(t, find.text('There first'));
      await search(t, 'Moonlit');
      await seen(t, find.text('Moonlit Garden'));
      expect(relay.connections, direct ? 0 : greaterThan(0));
      a.sync.dispose();
      await quit(t, a);
    });
  }

  testWidgets('a look at a chapter\'s end goes back with it unread; reading past the last chapter runs on into the one that came out since, to the end', (t) async {
    var a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final harbor = await src.detail((await src.search(SearchQuery(text: 'Iron'))).items.single);
    a.shelf.add(harbor);
    a.history.record(harbor.chapterOf(harbor.chapters[0]), 2);
    await quit(t, a);

    // Chapter 3 comes out while Hon is closed.
    site.more = 1;
    a = await launch(t);
    Gallery chapter(int n) => Gallery(source: harbor.source, id: harbor.id, title: harbor.title, kind: 'series', chapter: 'c$n', pages: 3);
    await section(t, tr('Library'));
    await until(t, () => 'being read', () => a.readingNow.of(a.libraryRows.rows(a.shelf.all, '')).isNotEmpty);
    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Continue'))}(: .*)?\$')));
    await until(t, () => 'chapter 2 opened', () => a.history.of(chapter(2)) != null);

    if (find.byType(Slider).hitTestable().evaluate().isEmpty) await tapOn(t, find.byType(PageView));
    final slider = t.getRect(await seen(t, find.byType(Slider)));
    await t.dragFrom(slider.centerLeft + const Offset(24, 0), Offset(slider.width, 0));
    await tapOn(t, find.byTooltip(tr('Back to page {page}', {'page': 1})));
    expect(a.history.finished(chapter(2)), isFalse);
    expect(a.history.of(chapter(2))?.page, 0);

    final end = find.text(tr("You're up to date"));
    for (var i = 0; i < 20 && end.hitTestable().evaluate().isEmpty; i++) {
      await t.fling(find.byType(PageView), const Offset(-250, 0), 1500);
      await t.pump(const Duration(seconds: 1));
    }
    await seen(t, end);
    expect(a.history.finished(chapter(2)), isTrue);
    expect(a.history.finished(chapter(3)), isTrue);
    await quit(t, a);
  });

  testWidgets('a Mihon backup comes in with its progress, is still there after a restart, and Undo takes it back then', (t) async {
    testPickFile = () async => mihonFile([
          mihonTitle('Solo', categories: [0], chapters: [mihonCh(1, read: true, at: 1762000000000), mihonCh(2)]),
          mihonTitle('Tower', chapters: [mihonCh(1)]),
        ], categories: ['Reading']);
    addTearDown(() => testPickFile = null);
    var a = await launch(t);
    await firstStart(t);
    await section(t, tr('Library'));
    await tapOn(t, find.text(tr('Import from Mihon…')));
    await tapOn(t, find.text(tr('Choose a backup…')));
    await tapOn(t, find.text(plural(2, 'Import 1 title', 'Import {n} titles')));
    await seen(t, find.text(plural(2, 'Imported 1 title', 'Imported {n} titles')));
    await quit(t, a);

    a = await launch(t);
    expect([for (final e in a.shelf.entries.values) e.gallery.title], ['Solo', 'Tower']);
    expect((await a.history.everything()).values.single.read, isTrue);
    await section(t, tr('Settings'));
    await tapOn(t, find.text(tr('Backup and reset')));
    await tapOn(t, find.text(tr('Import from Mihon')));
    await tapOn(t, find.text(tr('Undo the last import…')));
    await tapOn(t, find.text(plural(2, 'Remove 1 title', 'Remove {n} titles')));
    await seen(t, find.text(plural(2, '1 title left the library', '{n} titles left the library')));
    expect(a.shelf.entries, isEmpty);
    expect(await a.history.everything(), isEmpty);
    await quit(t, a);
  });

  testWidgets('a full backup of one device brings another its library, its place in each title and its extension', (t) async {
    var a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final g = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(g);
    a.history.record(g.chapterOf(g.chapters[1]), 1);
    final file = await a.backups.make();
    expect((jsonDecode(utf8.decode(gzip.decode(file))) as Map)['hon'], matches(r'^\d+\.\d+\.\d+'));
    await quit(t, a);

    final first = dir;
    addTearDown(() => first.delete(recursive: true));
    dir = await Directory.systemTemp.createTemp('hon_e2e');
    testPickFile = () async => file;
    addTearDown(() => testPickFile = null);
    a = await launch(t);
    await firstStart(t);
    await section(t, tr('Library'));
    await tapOn(t, find.text(tr('Import a full backup…')));
    await seen(t, find.text(tr("Add to what's here")));
    await tapOn(t, find.text(tr('Add')));
    await seen(t, find.text(tr('Your backup is in')));
    expect(find.text(tr('Not installed')), findsNothing);
    await quit(t, a);

    a = await launch(t);
    await section(t, tr('History'));
    await seen(t, find.text('Moonlit Garden'));
    expect(a.shelf.entries.keys, ['${FakeSite.extensionId}:1']);
    expect(a.sources.keys, contains(FakeSite.extensionId));
    await quit(t, a);
  });

  testWidgets('a first start through to reading a downloaded chapter, and all of it there after a restart', (t) async {
    var a = await launch(t);

    // The first start asks for a language; then the repo and its source, as a new user adds them.
    await firstStart(t);
    await section(t, tr('Extensions'));
    await tapOn(t, find.text(tr('Add a repo…')));
    await t.enterText(await seen(t, find.byType(TextField)), site.repoUrl);
    await tapOn(t, find.text(tr('Continue')));
    await tapOn(t, find.text(tr('Add')));
    await tapOn(t, find.text(tr('Install')));
    await seen(t, find.textContaining(' · ${tr('Installed', const {}, 'one')} · '));
    expect(a.sources.keys, contains(FakeSite.extensionId));

    await search(t, 'garden');
    await tapOn(t, onSource('Moonlit Garden'));
    if (find.byType(PickedBody).evaluate().isNotEmpty) await tapOn(t, find.text(tr('Details')));
    await seen(t, find.text('Chapter 3'));

    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Download'))} ')));
    await until(t, () => 'downloaded: ${a.downloads.tasks.map((x) => '${x.gallery.chapter} ${x.status.name} ${x.error}')}', () => a.downloads.tasks.length == 3 && a.downloads.tasks.every((x) => x.status == DlStatus.done));

    await tapOn(t, find.text('Chapter 2'));
    await until(t, () => 'read chapter 2', () => a.history.of(a.library.byKey['${FakeSite.extensionId}:1#c2']!.gallery) != null);

    // Another chapter from inside the reader: beside the page on a wide window, else in a panel.
    if (find.text('Chapter 3').hitTestable().evaluate().isEmpty) {
      await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
      await tapOn(t, find.byTooltip(tr('Chapters')));
    }
    await tapOn(t, find.text('Chapter 3'));
    await until(t, () => 'read chapter 3', () => a.history.of(a.library.byKey['${FakeSite.extensionId}:1#c3']!.gallery) != null);
    await quit(t, a);

    // Opened again with the site gone: the reading and the download are still there.
    await site.close();
    a = await launch(t);
    await section(t, tr('History'));
    await seen(t, find.text('Moonlit Garden'));
    expect(a.library.byKey.keys, contains('${FakeSite.extensionId}:1#c2'));
    await quit(t, a);
  });

  testWidgets('chapters of a site that wants a check wait together, and all come once it is passed from Downloads', (t) async {
    final a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'Moonlit Garden'))).items.single);
    a.extensions.browserCheck = (name, url, cookies, {required show, required person, required plain, required onScreen}) async =>
        show ? (cookies: [{'name': 'cf_clearance', 'value': FakeSite.pass}], userAgent: 'Browser/1') : null;
    site.guarded = true;
    await section(t, tr('Downloads'));
    if (find.textContaining(tr('Queue')).hitTestable().evaluate().isNotEmpty) await tapOn(t, find.textContaining(tr('Queue')));
    [for (final c in garden.chapters) garden.chapterOf(c)].forEach(a.downloads.add);
    await seen(t, find.text(tr('{site} needs a browser check', {'site': FakeSite.extensionName})));
    await until(t, () => 'waiting together', () => a.downloads.tasks.every((x) => a.downloads.wants(x) == 'browserCheck'));
    await tapOn(t, find.text(tr('Open the check')));
    await until(t, () => 'downloaded: ${a.downloads.tasks.map((x) => '${x.status.name} ${x.error}')}', () => a.downloads.tasks.length == 3 && a.downloads.tasks.every((x) => x.status == DlStatus.done));
    expect(find.text(tr('Open the check')), findsNothing);
    await quit(t, a);
  });

  testWidgets('waiting downloads are put in order in Downloads, and come in that order after a restart', (t) async {
    var a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    a.settings.set('dl.galleries', 1.0);

    await section(t, tr('Downloads'));
    await tapOn(t, find.text(tr('Queue')));
    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Pause all'))}')));
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);
    [for (final c in garden.chapters) garden.chapterOf(c)].forEach(a.downloads.add);
    final last = await seen(t, find.textContaining('Chapter 3'));
    isDesktop(t.element(last)) ? await t.tap(last, buttons: kSecondaryButton) : await t.longPress(last);
    await tapOn(t, find.text(tr('Download first')));
    expect([for (final x in a.downloads.tasks) x.gallery.chapter], ['c3', 'c1', 'c2']);
    await quit(t, a);

    site.hits.clear();
    a = await launch(t);
    await until(t, () => 'downloaded', () => a.downloads.tasks.length == 3 && a.downloads.tasks.every((x) => x.status == DlStatus.done));
    final order = [for (final h in site.hits) ?RegExp(r'^/img/1/(c\d)/').firstMatch(h)?[1]];
    expect({...order}.toList(), ['c3', 'c1', 'c2']);
    await quit(t, a);
  });

  testWidgets("Browse opens on the catalogue; a title there is read from its best copy on the user's source and added to the library as that title", (t) async {
    final a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);

    await section(t, tr('Browse'));
    await seen(t, find.text(tr('Data: MangaBaka')));
    await tapOn(t, find.text('Iron Harbor'));
    // Beside the covers on a wide window, else its page.
    if (find.byType(PickedBody).evaluate().isNotEmpty) await tapOn(t, find.text(tr('Details')));
    await tapOn(t, find.textContaining(tr('Versions')));
    await seen(t, find.textContaining('${FakeSite.extensionName} · '));
    final read = find.ancestor(of: find.text(tr('Read')), matching: find.byType(FilledButton));
    await until(t, () => 'Read enabled', () => read.evaluate().any((e) => (e.widget as FilledButton).onPressed != null));
    await tapOn(t, find.text(tr('Read')));
    await until(t, () => 'the first page of Iron Harbor asked for: ${site.hits.where((x) => x.startsWith('/img/'))}', () => site.hits.contains('/img/2/c1/1.png'));
    await t.binding.handlePopRoute();
    // Its name beside Read where there's room, its icon alone on a phone.
    await tapOn(t, find.byWidgetPredicate((w) => (w is Text && w.data == tr('Add to library')) || (w is Tooltip && w.message == tr('Add to library'))));
    await until(t, () => 'added as the catalogue title', () => a.shelf.hasCatalogue('mangabaka:102'));
    expect(a.shelf.entries.keys, ['${FakeSite.extensionId}:2']);
    await quit(t, a);
  });

  testWidgets("the user's own chapters are imported as a series, read, and still there after a restart with the originals gone", (t) async {
    final own = Directory(p.join(dir.path, 'own', 'My Series'));
    cbz(p.join(own.path, 'Chapter 1.cbz'), pages: 2);
    cbz(p.join(own.path, 'Chapter 2.cbz'), pages: 2);
    var a = await launch(t);
    await firstStart(t);
    await section(t, tr('Library'));
    testPick = (_) async => (paths: [own.path], skipped: const <String>[]);
    addTearDown(() => testPick = null);
    await tapOn(t, find.text(tr('Import a folder…')));
    await seen(t, find.text('My Series'));
    await tapOn(t, find.text(plural(1, 'Import 1 title', 'Import {n} titles')));
    await until(t, () => 'imported', () => a.shelf.entries.length == 1 && !a.localImport.running);
    await own.parent.delete(recursive: true);

    await tapOn(t, find.byType(GalleryCard));
    await tapOn(t, find.text('Chapter 2'));
    final key = '${a.shelf.entries.keys.single}#Chapter 2';
    await until(t, () => 'read chapter 2', () => a.history.of(a.library.byKey[key]!.gallery) != null);
    await quit(t, a);

    a = await launch(t);
    await section(t, tr('History'));
    await seen(t, find.text('My Series'));
    expect(a.library.byKey.keys, contains(key));

    // The Library goes on from there: chapter 1 is still to be read, chapter 2 was left open.
    await section(t, tr('Library'));
    await until(t, () => 'being read', () => a.readingNow.of(a.libraryRows.rows(a.shelf.all, '')).isNotEmpty);
    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Continue'))}(: .*)?\$')));
    await seen(t, find.byType(ReaderScreen));
    await quit(t, a);
  });

  testWidgets("a folder read where it is: its chapters are read, all of it is there after a restart without the drive, and a title taken out stays out", (t) async {
    var own = Directory(p.join(dir.path, 'drive')), away = p.join(dir.path, 'away');
    if (Platform.isAndroid) {
      // The phone's own storage, which Android opens to Hon only when the user says so.
      debugPrint('adb shell: appops set io.reader.hon.e2e MANAGE_EXTERNAL_STORAGE allow');
      var allowed = false;
      for (final end = DateTime.now().add(const Duration(seconds: 30)); !allowed && DateTime.now().isBefore(end);) {
        await t.pump(const Duration(milliseconds: 100));
        allowed = await sharedStorage()!.allowed();
      }
      expect(allowed, isTrue);
      own = Directory('/storage/emulated/0/Hon E2E drive');
      away = '${own.path} away';
      for (final x in [own, Directory(away)]) {
        if (x.existsSync()) x.deleteSync(recursive: true);
        addTearDown(() => x.existsSync() ? x.deleteSync(recursive: true) : null);
      }
    }
    for (var i = 1; i <= 2; i++) {
      cbz(p.join(own.path, 'My Series', 'Chapter $i.cbz'), pages: 2);
    }
    cbz(p.join(own.path, 'Alone.cbz'));
    // Android's shared storage dates a file just written a moment later.
    for (final f in own.listSync(recursive: true).whereType<File>()) {
      f.setLastModifiedSync(DateTime(2026));
    }
    final before = listing(own.path);
    var a = await launch(t);
    await firstStart(t);
    await section(t, tr('Library'));
    testPick = (_) async => (paths: [own.path], skipped: const <String>[]);
    addTearDown(() => testPick = null);
    await tapOn(t, find.text(tr('Import a folder…')));
    await tapOn(t, find.text(tr('Copy to the library')));
    await tapOn(t, find.text(tr('Leave where they are')).last);
    await tapOn(t, find.text(plural(2, 'Add 1 title', 'Add {n} titles')));
    await until(t, () => 'added', () => a.shelf.entries.length == 2 && !a.linked.checking(a.linked.folders.single));
    await tapOn(t, onSource('My Series'));
    await tapOn(t, find.text('Chapter 2'));
    final key = a.shelf.entries.values.firstWhere((e) => e.gallery.isSeries).key;
    await until(t, () => 'read chapter 2', () => a.library.byKey[key]!.chapters.any((c) => a.history.of(c.gallery) != null));
    await quit(t, a);

    await own.rename(away);
    a = await launch(t);
    await section(t, tr('Library'));
    await until(t, () => 'not connected', () => a.linked.missing(key) != null);
    await tapOn(t, onSource('My Series'));
    await seen(t, find.text(tr('Not connected: {folder}', {'folder': a.folder.named(own.path)})));
    await seen(t, find.text('Chapter 1'));
    expect(a.shelf.entries, hasLength(2));

    await Directory(away).rename(own.path);
    await a.linked.look();
    await until(t, () => 'connected', () => a.linked.missing(key) == null && !a.linked.checking(a.linked.folders.single));
    a.shelf.remove(key);
    await a.linked.checkAll();
    expect([for (final e in a.shelf.entries.values) e.gallery.title], ['Alone']);
    expect(listing(own.path), before);
    await quit(t, a);
  });

  testWidgets("a library from an extension that's gone moves to its best source with its progress, and is there after a restart", (t) async {
    var a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    Gallery old(String id, String title) => Gallery(
        source: 'old.site', id: id, title: title, kind: 'series', chapters: [for (var n = 1; n <= 2; n++) Chapter(id: 'ch-$n', title: '', number: n.toDouble())]);
    final garden = old('garden', 'Moonlit Garden');
    a.shelf.addAll([garden, old('nowhere', 'Nowhere Else')]);
    a.history.record(garden.chapterOf(garden.chapters.last)..pages = 8, 7);

    await section(t, tr('Library'));
    await tapOn(t, find.byTooltip(tr('More')));
    await tapOn(t, find.text(tr('Migrate library')));
    await tapOn(t, find.text(tr('Scan the whole library')));
    await tapOn(t, labelled(plural(1, 'Move 1 title', 'Move {n} titles')));
    const key = '${FakeSite.extensionId}:1';
    await until(t, () => 'moved', () => a.shelf.entries.containsKey(key));
    expect(a.shelf.entries.keys.toSet(), {key, 'old.site:nowhere'});
    await quit(t, a);

    a = await launch(t);
    await section(t, tr('Library'));
    await seen(t, find.descendant(of: find.byType(GalleryCard), matching: find.text('Moonlit Garden')));
    await a.history.loadSeries(key);
    expect([for (final e in a.history.readingsIn(key)!.values) (e.number, History.isFinished(e, e.pages))], [(2.0, true)]);
    await quit(t, a);
  });

  testWidgets('a filter the user adds hides what it matches, and deleting it shows it again', (t) async {
    final a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);

    await search(t, 'r');
    await seen(t, find.text('Paper Lanterns'));
    expect(a.settings.rules, isEmpty, reason: 'nothing is filtered until the user says so');

    await section(t, tr('Filters'));
    final quickAdd = find.byWidgetPredicate((w) => w is TextField && (w.decoration?.hintText ?? '').contains('artist=name'));
    await t.enterText(await seen(t, quickAdd), 'title=Lanterns');
    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Add'))}\$')));
    await seen(t, find.text('Lanterns'));
    await search(t, 'r');
    await seen(t, find.text('Iron Harbor'));
    await seen(t, find.text('Moonlit Garden'));
    expect(find.text('Paper Lanterns').hitTestable(), findsNothing);

    await section(t, tr('Filters'));
    await tapOn(t, labelled(RegExp('^${RegExp.escape(tr('Delete'))}\$')));
    await until(t, () => 'the rule deleted', () => a.settings.rules.isEmpty);
    await search(t, 'r');
    await seen(t, find.text('Paper Lanterns'));
    await quit(t, a);
  });

  testWidgets('adult content hidden at the first start leaves adult-only extensions out of the repo until shown', (t) async {
    site.adult = true;
    final a = await launch(t);
    await firstStart(t, adult: 'Hide');
    expect(a.settings.s('bl.adult'), 'hide');
    await section(t, tr('Extensions'));
    await tapOn(t, find.text(tr('Add a repo…')));
    await t.enterText(await seen(t, find.byType(TextField)), site.repoUrl);
    await tapOn(t, find.text(tr('Continue')));
    await tapOn(t, find.text(tr('Add')));
    final hidden = await seen(t, find.text(plural(1, '1 adult extension hidden · Show', '{n} adult extensions hidden · Show')));
    expect(find.text(tr('Install')), findsNothing);
    await t.tap(hidden);
    await tapOn(t, find.text(tr('Install')));
    await seen(t, find.textContaining(' · ${tr('Installed', const {}, 'one')} · '));

    await search(t, 'r');
    await seen(t, find.text(tr('{n} hidden by your settings · Show', {'n': 3})));
    expect(find.text('Iron Harbor').hitTestable(), findsNothing);

    await section(t, tr('Filters'));
    await seen(t, find.text(tr('Adult content')));
    a.settings.set('bl.adult', 'show');
    await search(t, 'r');
    await seen(t, find.text('Iron Harbor'));
    await quit(t, a);
  });

  testWidgets('a search the site refuses says why, and Retry shows the results once the site is back', (t) async {
    final a = await launch(t);
    await firstStart(t);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);

    site.failing['/api/search'] = 503;
    await search(t, 'lanterns');
    await seen(t, find.textContaining('Fake Site answered 503'));
    expect(find.text('Paper Lanterns').hitTestable(), findsNothing);

    site.failing.clear();
    await tapOn(t, labelled(RegExp('^(${RegExp.escape(tr('Retry'))}|${RegExp.escape(tr('Try again'))})\$')));
    await seen(t, find.text('Paper Lanterns'));
    await quit(t, a);
  });
}

/// Waits until [f] is on screen and can be tapped; real time, since the app runs for real. What
/// isn't on screen is looked for as a person would: down the page a part at a time, then from
/// its top again, since a small screen may show it only further down or have scrolled past it.
Future<Finder> seen(WidgetTester t, Finder f, {Duration within = const Duration(seconds: 30)}) async {
  final start = DateTime.now(), end = start.add(within);
  // Time for what is still loading to come in before the page moves.
  var look = start.add(const Duration(seconds: 1));
  while (f.hitTestable().evaluate().isEmpty) {
    final now = DateTime.now();
    if (f.evaluate().isNotEmpty) {
      await Scrollable.ensureVisible(f.evaluate().first, alignment: .5);
    } else if (now.isAfter(look)) {
      lookFurther();
      look = now.add(const Duration(milliseconds: 300));
    }
    if (now.isAfter(end)) {
      final shown = [for (final e in find.byType(Text).hitTestable().evaluate()) (e.widget as Text).data ?? ''];
      fail('Never saw $f; on screen: ${shown.where((s) => s.isNotEmpty).join(' | ')}');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
  return f.hitTestable().first;
}

/// Moves the biggest list on screen on by half its height, or back to its top from its end.
void lookFurther() {
  ScrollPosition? page;
  for (final e in find.byType(Scrollable).hitTestable().evaluate()) {
    final p = ((e as StatefulElement).state as ScrollableState).position;
    if (p.axis != Axis.vertical || !p.hasContentDimensions || p.maxScrollExtent <= 0) continue;
    if (page == null || p.viewportDimension > page.viewportDimension) page = p;
  }
  if (page == null) return;
  page.jumpTo(page.pixels >= page.maxScrollExtent - 1 ? 0 : (page.pixels + page.viewportDimension / 2).clamp(0, page.maxScrollExtent));
}

/// A source's card for [title], not the catalogue's.
Finder onSource(String title) => find.descendant(of: find.byType(GalleryCard), matching: find.text(title));

/// A control by its words, as text on desktop or as the tooltip of an icon on phones.
Finder labelled(Pattern words) => find.byWidgetPredicate((w) => switch (w) {
      Text(:final data?) => words.allMatches(data).isNotEmpty,
      Tooltip(:final message?) => words.allMatches(message).isNotEmpty,
      _ => false,
    });

/// A section from the sidebar, or on phones from the bottom bar, whose last slot opens the rest.
Future<void> section(WidgetTester t, String name) async {
  final bars = find.byWidgetPredicate((w) => w is Sidebar || w is NavigationBar);
  await seen(t, bars);
  final direct = find.descendant(of: bars, matching: find.text(name));
  if (direct.hitTestable().evaluate().isNotEmpty) return tapOn(t, direct);
  await tapOn(t, find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).last);
  await tapOn(t, find.text(name));
}

/// Taps [f] once it has come to rest: a dialog or page still sliding in moves its controls
/// away from where a tap would land, longest on a slow emulator.
Future<void> tapOn(WidgetTester t, Finder f) async {
  var at = t.getRect(await seen(t, f));
  for (var still = 0; still < 3;) {
    await t.pump(const Duration(milliseconds: 50));
    final now = t.getRect(await seen(t, f));
    still = now == at ? still + 1 : 0;
    at = now;
  }
  await t.tap(await seen(t, f));
  await t.pump(const Duration(milliseconds: 300));
}

Future<void> until(WidgetTester t, String Function() what, bool Function() test, {Duration within = const Duration(seconds: 60)}) async {
  final end = DateTime.now().add(within);
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('Never ${what()}');
    await t.pump(const Duration(milliseconds: 100));
  }
}
