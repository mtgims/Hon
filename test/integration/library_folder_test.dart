// Changing the library's folder: what was downloaded comes along, and nothing is lost whatever
// interrupts it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/local_import.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';
import 'package:path/path.dart' as p;

import '../support/fake_site.dart';
import '../support/fake_storage.dart';
import '../support/harness.dart';
import '../support/local_files.dart';

const id = FakeSite.extensionId;
const chapters = {'$id:1#c1', '$id:1#c2', '$id:1#c3'};

Map<String, List<int>> filesIn(String dir) => {
      if (Directory(dir).existsSync())
        for (final e in Directory(dir).listSync(recursive: true).whereType<File>()) p.relative(e.path, from: dir): e.readAsBytesSync(),
    };

void main() {
  late Harness h;
  late FakeStorage phone;
  late App app;
  late String home;

  Future<void> download(String format) async {
    final src = await h.install(app);
    app.settings.set('dl.format', format);
    app.downloads.add(await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single));
  }

  setUp(() async {
    h = await Harness.start();
    phone = FakeStorage(await Directory.systemTemp.createTemp('hon_shared'))..isAllowed = true;
    addTearDown(() => phone.dir.delete(recursive: true));
    app = await h.open(storage: phone);
    home = await phone.home();
  });

  for (final format in ['cbz', 'folder']) {
    test('a $format library moves whole: same files, same dates, nothing left behind', () async {
      await download(format);
      await settled(app.downloads);
      final before = filesIn(h.libraryDir);
      expect(before, isNotEmpty);
      final old = DateTime.utc(2024, 3, 2, 10);
      for (final it in app.library.items.single.chapters) {
        await Process.run('touch', ['-m', '-d', '2024-03-02T10:00:00Z', it.path]);
      }
      await app.library.scan();

      await app.folder.use(home, bring: true);
      expect(app.root, home);
      expect(app.library.byKey.keys, containsAll(chapters), reason: 'they show before they are brought');
      final seen = <MoveProgress>[];
      await app.folder.bringRest(Stop(), progress: seen.add);

      expect(filesIn(home), before);
      expect(Directory(h.libraryDir).existsSync(), isFalse);
      final (:done, :titles, :total, :left) = seen.last;
      expect((done, titles, total, left), (1.0, 1, 1, null), reason: 'its chapters are one title');
      expect(app.folder.rest, isEmpty);
      expect(app.library.items.single.path, p.join(home, id, 'Moonlit Garden [1]'));
      expect({for (final c in app.library.items.single.chapters) c.added.toUtc()}, {old});

      await h.close(app);
      app = await h.open(storage: phone);
      expect(app.root, home);
      expect(app.library.byKey.keys, containsAll(chapters));
    });
  }

  for (final format in ['cbz', 'folder']) {
    for (final part in [1, 2, 3, 4]) {
      test('a $format move cut off after $part of its parts shows every title after a restart, and goes on', () async {
        await download(format);
        await settled(app.downloads);
        final before = filesIn(h.libraryDir);
        await app.folder.use(home, bring: true);
        for (final u in planMove(h.libraryDir, home).take(part)) {
          await bringUnit(u, rename: false);
        }

        await h.close(app);
        app = await h.open(storage: phone);
        expect(app.folder.rest, [h.libraryDir]);
        expect(app.library.byKey.keys, unorderedEquals([...chapters, '$id:1']));

        await app.folder.bringRest(Stop());
        expect(filesIn(home), before);
        expect(app.folder.rest, isEmpty);
        expect(Directory(h.libraryDir).existsSync(), isFalse);
      });
    }
  }

  test('a move cut off inside a chapter hides the half that came, and finishes it', () async {
    await download('folder');
    await settled(app.downloads);
    final before = filesIn(h.libraryDir);
    await app.folder.use(home, bring: true);
    final plan = planMove(h.libraryDir, home), u = plan.firstWhere((u) => u.kind == MoveKind.pages);
    await bringUnit(plan.firstWhere((u) => u.kind == MoveKind.seriesFirst));
    // As the copy leaves it: the mark, a page, and one half written.
    void put(String name, List<int> bytes) => File(p.join(u.to, name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    put('.incomplete', 'moved from ${u.from}'.codeUnits);
    put('001.png', File(p.join(u.from, '001.png')).readAsBytesSync());
    put('002.png', [1, 2]);
    await app.library.scan();
    expect(app.library.byKey.keys, unorderedEquals([...chapters, '$id:1']));
    await app.folder.bringRest(Stop());
    expect(filesIn(home), before);
  });

  test('a stopped move leaves the rest to bring', () async {
    await download('cbz');
    await settled(app.downloads);
    await app.folder.use(home, bring: true);
    await expectLater(app.folder.bringRest(Stop()..stop()), throwsA(isA<Stopped>()));
    expect(app.folder.rest, [h.libraryDir]);
    expect(app.library.byKey.keys, containsAll(chapters));
  });

  test('a running download stops before the folder changes and finishes in the new one', () async {
    final gate = h.site.holdPages = Completer<void>();
    await download('folder');
    await until(app.downloads, () => app.downloads.tasks.any((t) => t.status == DlStatus.running && t.gallery.chapter.isNotEmpty));
    final moving = app.folder.use(home, bring: true);
    gate.complete();
    h.site.holdPages = null;
    await moving;
    await app.folder.bringRest(Stop());
    await settled(app.downloads);
    expect([for (final t in app.downloads.tasks) (t.status, t.error)], everyElement((DlStatus.done, '')));
    expect(app.library.byKey.keys, containsAll(chapters));
    expect(filesIn(h.libraryDir), isEmpty);
    expect(filesIn(home).keys.where((f) => f.endsWith('.incomplete') || f.endsWith('.part')), isEmpty);
  });

  test('a running import lets the folder change between two titles and goes on in the new one', () async {
    final mine = await Directory.systemTemp.createTemp('hon_mine');
    addTearDown(() => mine.delete(recursive: true));
    cbz(p.join(mine.path, 'Saga', 'Chapter 1.cbz'));
    Future<ImportPlan> look(List<String> names) =>
        app.localImport.look((paths: [for (final n in names) p.join(mine.path, n)], skipped: const []));
    await app.localImport.start(await look(['Saga']));
    cbz(p.join(mine.path, 'Saga', 'Chapter 2.cbz'));
    for (final n in ['Akira', 'Domu']) {
      images(p.join(mine.path, n), 3);
    }
    final plan = await look(['Akira', 'Domu', 'Saga']);

    Future<void>? moving;
    var there = <String>{};
    app.localImport.addListener(() {
      if (moving != null || app.localImport.run?.title != 'Domu') return;
      moving = () async {
        await app.folder.use(home, bring: true);
        await app.folder.bringRest(Stop());
        there = {for (final i in app.library.items) i.gallery.title};
      }();
    });
    final run = await app.localImport.start(plan);
    await moving;
    await app.library.scan();

    expect((run.imported, run.failed.length), (3, 0));
    expect(there, containsAll(['Akira', 'Domu', 'Saga']));
    expect(filesIn(h.libraryDir), isEmpty);
    expect({for (final e in app.shelf.entries.values) e.gallery.title}, {'Akira', 'Domu', 'Saga'});
    final saga = app.library.items.singleWhere((i) => i.gallery.title == 'Saga');
    expect(p.isWithin(home, saga.path), isTrue);
    expect([for (final c in saga.chapters) c.gallery.chapter], ['Chapter 1', 'Chapter 2']);
    expect(filesIn(home).keys.where((f) => f.endsWith('.incomplete') || f.endsWith('.part')), isEmpty);
  });

  test('an import started while the library moves waits for the new folder', () async {
    final mine = await Directory.systemTemp.createTemp('hon_mine');
    addTearDown(() => mine.delete(recursive: true));
    images(p.join(mine.path, 'Akira'), 2);
    final plan = await app.localImport.look((paths: [p.join(mine.path, 'Akira')], skipped: const []));
    final moved = Completer<void>();
    final moving = app.library.writes.whole(() => moved.future);
    final importing = app.localImport.start(plan);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(filesIn(h.libraryDir), isEmpty);
    moved.complete();
    await moving;
    expect((await importing).imported, 1);
  });

  test("titles never mix with others by their name, and the user's other files stay", () async {
    void put(String root, String at, String text) => File(p.join(root, at))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    for (final (root, whose) in [(h.libraryDir, 'mine'), (home, 'theirs')]) {
      put(root, 'A/001.png', whose);
      put(root, 'Twice/001.png', 'same');
      put(root, 'B.cbz', whose);
      put(root, 'S/info.json', '{"source":"x","id":"$whose","title":"S","kind":"series"}');
      put(root, 'S/1/001.png', whose);
    }
    put(h.libraryDir, 'A/002.png', 'mine only');
    put(h.libraryDir, 'A/notes.txt', 'notes');
    put(h.libraryDir, 'photo.png', 'at the root, no title');
    await app.library.scan();
    await app.folder.use(home, bring: true);
    await app.folder.bringRest(Stop());
    expect({for (final e in filesIn(home).entries) if (!e.key.endsWith('info.json')) e.key: String.fromCharCodes(e.value)}, {
      'A/001.png': 'theirs',
      'A (2)/001.png': 'mine',
      'A (2)/002.png': 'mine only',
      'Twice/001.png': 'same',
      'B.cbz': 'theirs',
      'B (2).cbz': 'mine',
      'S/1/001.png': 'theirs',
      'S (2)/1/001.png': 'mine',
    });
    expect(filesIn(h.libraryDir).keys, unorderedEquals(['A/notes.txt', 'photo.png']));
  });

  test("a title that can't be read stays to be moved, and the others come", () async {
    for (final x in ['One', 'Two', 'Three']) {
      File(p.join(h.libraryDir, x, '001.png'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(x);
    }
    File(p.join(h.libraryDir, 'Two', 'notes.txt')).writeAsStringSync('so the folder is copied, not renamed');
    await Process.run('chmod', ['000', p.join(h.libraryDir, 'Two', '001.png')]);
    await app.library.scan();
    await app.folder.use(home, bring: true);
    await expectLater(app.folder.bringRest(Stop()), throwsA(isA<NotMoved>().having((e) => '$e', 'said as', 'Two: Permission denied')));
    expect(filesIn(home).keys, unorderedEquals(['One/001.png', 'Three/001.png', 'Two/.incomplete']));
    expect(app.folder.rest, [h.libraryDir]);

    await Process.run('chmod', ['600', p.join(h.libraryDir, 'Two', '001.png')]);
    expect(await app.folder.bringRest(Stop()), isTrue);
    expect(filesIn(home).keys, unorderedEquals(['One/001.png', 'Three/001.png', 'Two/001.png']));
  });

  test("a chapter that can't be read keeps its series' details with it", () async {
    await download('folder');
    await settled(app.downloads);
    final page = p.join(h.libraryDir, id, 'Moonlit Garden [1]', '002 Chapter 2', '001.png');
    File(p.join(p.dirname(page), 'notes.txt')).writeAsStringSync('so the folder is copied, not renamed');
    await Process.run('chmod', ['000', page]);
    await app.folder.use(home, bring: true);
    await expectLater(app.folder.bringRest(Stop()), throwsA(isA<NotMoved>()));
    expect(app.library.byKey.keys, unorderedEquals([...chapters, '$id:1']));
    expect(File(p.join(h.libraryDir, id, 'Moonlit Garden [1]', 'info.json')).existsSync(), isTrue);
  }, skip: Platform.isWindows);

  test("a folder that can't be deleted from is copied, and Hon says its files stayed", () async {
    final one = File(p.join(h.libraryDir, 'One', '001.png'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('one');
    await app.library.scan();
    await app.folder.use(home, bring: true);
    await Process.run('chmod', ['555', one.parent.path, h.libraryDir]);
    addTearDown(() => Process.run('chmod', ['755', h.libraryDir, one.parent.path]));
    expect(await app.folder.bringRest(Stop()), isFalse);
    expect(File(p.join(home, 'One', '001.png')).readAsStringSync(), 'one');
    expect(one.existsSync(), isTrue);
    expect(app.folder.rest, isEmpty);
    expect(app.library.items.single.path, p.join(home, 'One'));
  });

  void put(String root, String at, String text) => File(p.join(root, at))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
  Map<String, String> textsIn(String dir) => {for (final e in filesIn(dir).entries) e.key: String.fromCharCodes(e.value)};

  test('where the library is now is on the disk before any title moves', () async {
    put(h.libraryDir, 'A/001.png', 'a');
    await app.library.scan();
    await app.folder.use(home, bring: true);
    final saved = jsonDecode(File(p.join(h.dir.path, 'data', 'settings.json')).readAsStringSync()) as Map;
    expect([saved['dl.dir'], saved['lib.rest']], [home, [h.libraryDir]]);
  });

  test("a new folder that can't be saved changes nothing", () async {
    put(h.libraryDir, 'A/001.png', 'a');
    await app.library.scan();
    await app.settings.flush();
    final data = p.join(h.dir.path, 'data');
    await Process.run('chmod', ['555', data]);
    addTearDown(() => Process.run('chmod', ['755', data]));
    await expectLater(app.folder.use(home, bring: true), throwsA(isA<FileSystemException>()));
    expect([app.root, app.folder.rest], [h.libraryDir, isEmpty]);
    expect(app.library.items.single.path, p.join(h.libraryDir, 'A'));
    await Process.run('chmod', ['755', data]);
  }, skip: Platform.isWindows);

  test("titles in an old folder Hon isn't allowed into any more still wait to be moved", () async {
    await app.folder.use(home);
    put(home, 'A/001.png', 'a');
    await app.library.scan();
    await app.folder.use(app.folder.own, bring: true);
    // As Android shows it: the folder is there, without what's in it.
    phone.isAllowed = false;
    final out = Directory(home).renameSync('$home-out');
    Directory(home).createSync();
    await expectLater(app.folder.bringRest(Stop()), throwsA(isA<FolderClosed>()));
    expect(app.folder.rest, [home]);

    phone.isAllowed = true;
    Directory(home).deleteSync();
    out.renameSync(home);
    await app.folder.bringRest(Stop());
    expect(textsIn(h.libraryDir), {'A/001.png': 'a'});
  });

  for (final others in [false, true]) {
    test("a series that needs another name never gets one of the library's own${others ? ', nor its details' : ''}", () async {
      String about(String id) => '{"source":"x","id":"$id","title":"S","kind":"series"}';
      put(home, 'S/info.json', about('theirs'));
      put(home, 'S/1/001.png', 'theirs');
      // Enough files that the two series are brought side by side.
      for (var i = 1; i <= 60; i++) {
        put(h.libraryDir, 'S/$i/001.png', 'first $i');
        put(h.libraryDir, 'S (2)/$i/001.png', 'second $i');
      }
      put(h.libraryDir, 'S/info.json', about('first'));
      if (others) put(h.libraryDir, 'S (2)/info.json', about('second'));
      await app.library.scan();
      await app.folder.use(home, bring: true);
      await app.folder.bringRest(Stop());
      expect(textsIn(home), {
        'S/info.json': about('theirs'),
        'S/1/001.png': 'theirs',
        'S (3)/info.json': about('first'),
        if (others) 'S (2)/info.json': about('second'),
        for (var i = 1; i <= 60; i++) ...{'S (3)/$i/001.png': 'first $i', 'S (2)/$i/001.png': 'second $i'},
      });
    });
  }

  test("a whole title isn't taken for an unfinished download of it", () async {
    for (final root in [h.libraryDir, home]) {
      put(root, 'A/001.png', 'one');
      put(root, 'A/002.png', 'two');
    }
    put(home, 'A/.incomplete', '');
    await app.library.scan();
    await app.folder.use(home, bring: true);
    await app.folder.bringRest(Stop());
    expect(app.library.items.map((i) => i.path), [p.join(home, 'A (2)')]);
    expect(textsIn(home), {'A/001.png': 'one', 'A/002.png': 'two', 'A/.incomplete': '', 'A (2)/001.png': 'one', 'A (2)/002.png': 'two'});
  });

  test('a folder of pages with titles inside it keeps its name', () async {
    put(h.libraryDir, 'A/001.png', 'outer');
    for (var i = 1; i <= 120; i++) {
      put(h.libraryDir, 'A/$i/001.png', 'inner $i');
    }
    await app.folder.use(home, bring: true);
    await app.folder.bringRest(Stop());
    expect(textsIn(home), {'A/001.png': 'outer', for (var i = 1; i <= 120; i++) 'A/$i/001.png': 'inner $i'});
  });

  test("an archive's details come even when a copy of the archive is already there", () async {
    for (final root in [h.libraryDir, home]) {
      put(root, 'B.cbz', 'same');
    }
    put(h.libraryDir, 'B.cbz.json', '{"title":"B"}');
    await app.folder.use(home, bring: true);
    await app.folder.bringRest(Stop());
    expect(textsIn(home), {'B.cbz': 'same', 'B.cbz.json': '{"title":"B"}'});
  });

  test('the same folder by another path is left alone', () async {
    File(p.join(h.libraryDir, 'A', '001.png'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
    final link = Link(p.join(phone.dir.path, 'link'))..createSync(h.libraryDir);
    await app.folder.use(link.path, bring: true);
    expect(app.folder.rest, isEmpty);
    // Even if a move started: each title is its own copy.
    for (final u in planMove(h.libraryDir, link.path)) {
      await bringUnit(u);
    }
    expect(File(p.join(h.libraryDir, 'A', '001.png')).readAsStringSync(), 'x');
  });

  test('a folder that can only be copied to gets a checked copy with its date', () async {
    final from = File(p.join(h.libraryDir, 'a.cbz'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.generate(3 << 20, (i) => i % 251))
      ..setLastModifiedSync(DateTime.utc(2023, 5, 6));
    final bytes = from.readAsBytesSync(), to = p.join(home, 'sub', 'a.cbz');
    await bringUnit(MoveUnit(MoveKind.archive, from.path, to, const [''], bytes.length, DateTime.now()), rename: false);
    expect(File(to).readAsBytesSync(), bytes);
    expect(File(to).lastModifiedSync().toUtc(), DateTime.utc(2023, 5, 6));
    expect(from.existsSync(), isFalse);
    expect(filesIn(home).keys, ['sub/a.cbz']);
  });

  test("a folder that can't be written to changes nothing", () async {
    File(home).writeAsStringSync('a file by its name');
    await expectLater(app.folder.use(home), throwsA(isA<FileSystemException>()));
    expect(app.root, h.libraryDir);
    expect(app.folder.mustAsk, isTrue);
  });

  test('a reset or an imported settings file keeps the folder', () async {
    await app.folder.use(home);
    app.settings.resetAll();
    expect(app.root, home);
    app.settings.resetGroup('Downloads');
    expect(app.root, home);
    app.settings.import({'dl.dir': '/home/someone/Hon', 'theme.mode': 'dark'});
    expect(app.root, home);
    expect(app.settings.s('theme.mode'), 'dark');
    expect(app.folder.mustAsk, isFalse);
  });

  test("a folder Hon isn't allowed into any more is told apart from an empty one", () async {
    await app.folder.use(home);
    expect(await app.folder.reachable(), isTrue);
    phone.isAllowed = false;
    expect(await app.folder.reachable(), isFalse);
  });

  test('folders are named as file apps name them', () {
    expect(app.folder.shown('/storage/emulated/0/Hon'), 'Internal storage/Hon');
    expect(app.folder.shown('/storage/1A2B-3C4D/Comics/Hon'), 'SD card/Comics/Hon');
    expect(app.folder.shown(h.libraryDir), 'Inside the app');
    expect(app.folder.named(h.libraryDir), "the app's own folder");
  });

  test("a folder every app shares gets one of Hon's own inside", () async {
    for (final (picked, used) in [
      ('/storage/emulated/0/Manga', '/storage/emulated/0/Manga'),
      ('/storage/emulated/0/Pictures', '/storage/emulated/0/Pictures/Hon'),
      ('/storage/emulated/0/Pictures/Comics', '/storage/emulated/0/Pictures/Comics'),
      ('/storage/emulated/0', '/storage/emulated/0/Hon'),
      ('/storage/1A2B-3C4D', '/storage/1A2B-3C4D/Hon'),
      ('/storage/1A2B-3C4D/DCIM', '/storage/1A2B-3C4D/DCIM/Hon'),
      ('/storage/1A2B-3C4D/Comics', '/storage/1A2B-3C4D/Comics'),
    ]) {
      phone.picks = picked;
      expect(await app.folder.pick(), used, reason: picked);
    }
    phone.picks = null;
    expect(await app.folder.pick(), isNull);
  });
}
