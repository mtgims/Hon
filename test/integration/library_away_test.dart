// The library's folder is on a drive that is taken out: its titles stay, nothing is written in its
// place, and what waited goes on when it's back.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import '../support/fake_storage.dart';
import '../support/harness.dart';

void main() {
  late Harness h;
  late App app;
  late Source src;
  late Gallery garden;
  late String away;

  setUp(() async {
    h = await Harness.start();
    app = await h.open();
    src = await h.install(app);
    app.settings.set('dl.format', 'cbz');
    garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);
    app.downloads.add(garden.chapterOf(garden.chapters.first));
    await settled(app.downloads);
    away = '${h.libraryDir}-away';
  });

  void unplug({bool leavesPlace = false}) {
    Directory(h.libraryDir).renameSync(away);
    if (leavesPlace) Directory(h.libraryDir).createSync();
  }

  void plugIn() {
    if (Directory(h.libraryDir).existsSync()) Directory(h.libraryDir).deleteSync();
    Directory(away).renameSync(h.libraryDir);
  }

  for (final empty in [false, true]) {
    final how = empty ? 'its place left empty' : 'its place gone';
    group(how, () {
      test('the titles stay through scans and a restart, and are the same once it is back', () async {
        final keys = app.library.byKey.keys.toSet();
        expect(keys, hasLength(2));
        unplug(leavesPlace: empty);
        await app.library.scan();
        expect([app.library.byKey.keys.toSet(), app.library.away], [keys, empty ? Away.empty : Away.missing]);
        await app.library.rescan();
        await app.library.scan(only: [app.library.items.single.path]);
        expect(app.library.byKey.keys.toSet(), keys);

        await h.close(app);
        app = await h.open();
        expect([app.library.byKey.keys.toSet(), app.library.away != null], [keys, true]);

        plugIn();
        expect(await app.library.look(), isTrue);
        await app.library.scan();
        expect([app.library.byKey.keys.toSet(), app.library.away], [keys, null]);
        expect(await app.library.pages(app.library.byKey['${garden.key}#c1']!), isNotEmpty);
      });

      test('a download waits, writes nothing, and goes on by itself', () async {
        unplug(leavesPlace: empty);
        app.downloads.add(garden.chapterOf(garden.chapters[1]));
        await until(app.library, () => app.library.away != null, within: const Duration(seconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect((app.downloads.tasks.last.status, app.downloads.going), (DlStatus.queued, 0));
        expect(h.libraryFiles(), isEmpty);
        expect(Directory(h.libraryDir).existsSync(), empty);

        plugIn();
        await app.library.look();
        await settled(app.downloads);
        expect(app.library.items.single.chapters, hasLength(2));
      });

      test('taken out while pages are on the way, it makes nothing in its place', () async {
        final hold = h.site.holdPages = Completer<void>();
        app.downloads.add(garden.chapterOf(garden.chapters[1]));
        await poll(() => h.site.hits.any((x) => x.startsWith('/img/1/c2/')));
        unplug(leavesPlace: empty);
        hold.complete();
        h.site.holdPages = null;
        await until(app.downloads, () => app.library.away != null && app.downloads.tasks.last.status == DlStatus.queued, within: const Duration(seconds: 20));
        expect(h.libraryFiles(), isEmpty);
        final fetched = h.site.hits.where((x) => x.startsWith('/img/1/c2/')).length;
        plugIn();
        await app.library.look();
        await settled(app.downloads);
        expect(app.library.items.single.chapters, hasLength(2));
        expect(h.site.hits.where((x) => x.startsWith('/img/1/c2/')).length, fetched, reason: 'the pages it had are used');
      });

      test('deleting a title says why it cannot, and the title stays', () async {
        unplug(leavesPlace: empty);
        await expectLater(app.library.delete(app.library.items.single), throwsA(isA<NotConnected>()));
        expect(app.library.items, hasLength(1));
      });

      test('a chapter says it is not connected', () async {
        unplug(leavesPlace: empty);
        await expectLater(app.library.pages(app.library.byKey['${garden.key}#c1']!), throwsA(predicate((e) => '$e' == 'Not connected: ${h.libraryDir}')));
      });

      test('started empty on purpose, its titles go and downloads go on', () async {
        unplug(leavesPlace: empty);
        await app.library.scan();
        await app.library.startEmpty();
        expect([app.library.items, app.library.away], [isEmpty, null]);
        app.downloads.add(garden.chapterOf(garden.chapters[1]));
        await settled(app.downloads);
        expect(app.library.items.single.chapters.map((c) => c.gallery.chapter), ['c2']);
        await h.close(app);
        app = await h.open();
        expect(app.library.items.single.chapters.map((c) => c.gallery.chapter), ['c2'], reason: 'the index let go of them too');
      });
    });
  }

  test('used empty while the folder is still being looked for, it is not away', () async {
    unplug(leavesPlace: true);
    await app.library.look();
    expect(app.library.away, Away.empty);
    final answer = Completer<void>();
    final looked = IOOverrides.runZoned(app.library.look, createDirectory: (path) => _Slow(path, answer.future));
    await app.library.startEmpty();
    answer.complete();
    expect(await looked, isTrue);
    expect([app.library.items, app.library.away], [isEmpty, null]);
  });

  test('a title that was deleted is gone, and one that cannot be read stays', () async {
    app.downloads.add((await src.search(SearchQuery(text: 'Lanterns'))).items.single);
    await settled(app.downloads);
    final lanterns = app.library.items.firstWhere((i) => i.gallery.title == 'Paper Lanterns'), other = app.library.items.firstWhere((i) => i != lanterns);
    await Process.run('chmod', ['000', other.path]);
    addTearDown(() => Process.run('chmod', ['755', other.path]));
    Directory(lanterns.path).deleteSync(recursive: true);
    await app.library.scan();
    expect([app.library.items.map((i) => i.gallery.title).toList(), app.library.away], [['Moonlit Garden'], null]);
  }, skip: Platform.isWindows ? 'no chmod' : false);

  test('its last title deleted during a scan, the library is empty and not away', () async {
    await app.library.scan();
    final scan = app.library.scan();
    // The scan is on its isolate by now, with the title among those it knows.
    await Future<void>.delayed(Duration.zero);
    Directory('${h.libraryDir}/test.fakesite').deleteSync(recursive: true);
    app.library
      ..items = []
      ..byKey = {};
    await scan;
    expect([app.library.items, app.library.away], [isEmpty, null]);
  });

  test("covers that can't be read don't each go looking for the folder", () async {
    Directory(h.libraryDir).renameSync('${h.libraryDir}-out');
    var looks = 0;
    app.library.mayOpen = (_) async {
      looks++;
      return true;
    };
    final pages = Directory('${h.libraryDir}/Loose');
    await expectLater(app.library.cover(LibraryItem(Gallery(source: 'local', id: 'loose', title: 'Loose'), pages.path, DateTime(2026))), throwsA(isA<FileSystemException>()));
    expect(looks, 0);
  });

  test('an old folder whose drive is out still waits to be brought', () async {
    final drive = Directory('${h.libraryDir}-drive')..createSync(), old = '${drive.path}/Hon', now = '${h.libraryDir}-now';
    await app.folder.use(old, bring: true);
    await app.folder.bringRest(Stop());
    await app.folder.use(now, bring: true);
    drive.renameSync('${drive.path}-out');
    await app.library.scan();
    await expectLater(app.folder.bringRest(Stop()), throwsA(isA<NotConnected>()));
    expect([app.folder.rest, app.library.items.length], [[old], 1]);
    Directory('${drive.path}-out').renameSync(drive.path);
    await app.folder.bringRest(Stop());
    expect([app.folder.rest, app.library.items.single.path.startsWith(now)], [isEmpty, true]);
  });

  test('an old folder that lies empty with its titles nowhere else still waits too', () async {
    final old = '${h.libraryDir}-old', now = '${h.libraryDir}-now';
    await app.folder.use(old, bring: true);
    await app.folder.bringRest(Stop());
    await app.folder.use(now, bring: true);
    Directory(old).renameSync('$old-out');
    Directory(old).createSync();
    await expectLater(app.folder.bringRest(Stop()), throwsA(isA<NotConnected>()));
    expect(app.folder.rest, [old]);
    Directory(old).deleteSync();
    Directory('$old-out').renameSync(old);
    await app.folder.bringRest(Stop());
    expect([app.folder.rest, app.library.items.single.path.startsWith(now)], [isEmpty, true]);
  });

  test('a folder that never held anything is just made', () async {
    final fresh = await Harness.start(on: h.site);
    final b = await fresh.open(), s = await fresh.install(b);
    expect((b.library.away, Directory(fresh.libraryDir).existsSync()), (null, false));
    b.downloads.add((await s.search(SearchQuery(text: 'Lanterns'))).items.single);
    await settled(b.downloads);
    expect(b.library.items, hasLength(1));
  });

  test('without access to its files the titles stay, and come back with it', () async {
    final phone = FakeStorage(await Directory.systemTemp.createTemp('hon_shared'))..isAllowed = true;
    addTearDown(() => phone.dir.delete(recursive: true));
    await h.close(app);
    app = await h.open(storage: phone);
    await app.folder.use(await phone.home(), bring: false);
    app.downloads.add(garden.chapterOf(garden.chapters.first));
    await settled(app.downloads);
    expect(app.library.items, hasLength(1));
    phone.isAllowed = false;
    await app.library.scan();
    expect([app.library.items.length, app.library.away, '${app.library.whyAway()}'], [1, Away.closed, startsWith("Hon can't open")]);
    phone.isAllowed = true;
    await app.library.look();
    expect((app.library.items.length, app.library.away), (1, null));
  });
}

/// An empty folder on a drive that answers once [ready].
class _Slow extends Fake implements Directory {
  _Slow(this.path, this.ready);
  @override
  final String path;
  final Future<void> ready;
  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => Stream.fromFuture(ready).where((_) => false).cast();
}
