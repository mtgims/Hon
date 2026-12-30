import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/archive_copy.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/local_import.dart';
import 'package:hon/core/local_works.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

/// No room left for a copy of anything under [from].
final class _FullDisk extends IOOverrides {
  _FullDisk(this.from);
  final String from;
  int refused = 0;

  @override
  File createFile(String path) => p.isWithin(from, path) ? _NoRoom(this, path) : super.createFile(path);
}

class _NoRoom extends Fake implements File {
  _NoRoom(this.disk, this.path);
  final _FullDisk disk;
  @override
  final String path;

  // Linux's answer.
  @override
  Future<File> copy(String to) async {
    disk.refused++;
    throw FileSystemException('Cannot copy file to \'$to\'', path, const OSError('No space left on device', 28));
  }
}

/// What the import's journal says each time a half-written archive is opened.
final class _Journal extends IOOverrides {
  _Journal(this.path);
  final String path;
  final said = <String>{};

  @override
  File createFile(String x) {
    final journal = super.createFile(path);
    if (x.endsWith('.cbz.part') && journal.existsSync()) said.addAll(journal.readAsLinesSync());
    return super.createFile(x);
  }
}

String _target(Link l) {
  try {
    return l.targetSync();
  } on FileSystemException {
    return '';
  }
}

void main() {
  late Directory dir;
  late App a;

  Future<App> open() async {
    final x = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null));
    await x.start();
    return x;
  }

  Future<void> close(App x) async {
    await x.flush();
    await x.history.db.close();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-import');
    a = await open();
  });
  tearDown(() async {
    await close(a);
    await dir.delete(recursive: true);
  });

  String mine(String path) => p.joinAll([dir.path, 'mine', ...path.split('/')]);
  Future<ImportPlan> look(List<String> paths) => a.localImport.look((paths: [for (final x in paths) mine(x)], skipped: const []));
  List<String> library() => Directory(a.root).existsSync() ? (listing(a.root).keys.toList()..sort()) : [];
  LibraryItem item(String title) => a.library.items.singleWhere((i) => i.gallery.title == title);

  test('a folder of chapters becomes a series in the library, its originals untouched', () async {
    cbz(mine('My Series/Chapter 1.cbz'), pages: 2, comicInfo: '<ComicInfo><Writer>Ann</Writer><Summary>About it</Summary></ComicInfo>');
    images(mine('My Series/Chapter 2'), 3);
    File(mine('My Series/cover.png')).writeAsBytesSync(png(5));
    final before = listing(mine('My Series'));

    final plan = await look(['My Series']);
    final cat = a.shelf.addCategory('Mine');
    plan.put([cat.id]);
    final run = await a.localImport.start(plan);

    expect(run.failed, isEmpty);
    expect(run.imported, 1);
    expect(listing(mine('My Series')), before);
    final it = item('My Series');
    final home = p.relative(it.path, from: a.root);
    expect(home, matches(RegExp(r'^local[/\\]My Series \[[0-9a-f]{12}\]$')));
    expect(library(), [for (final x in ['Chapter 1.cbz', 'Chapter 2/1.png', 'Chapter 2/2.png', 'Chapter 2/3.png', 'Chapter 2/info.json', 'cover.png', 'info.json']) p.joinAll([home, ...x.split('/')])]);
    expect(p.basename(it.art!.path), 'cover.png');
    expect([for (final c in it.chapters) (c.gallery.chapter, c.gallery.chapterNumber, c.gallery.pages)], [('Chapter 1', 1, 2), ('Chapter 2', 2, 3)]);
    expect((it.gallery.description, it.gallery.tags.single.key), ('About it', 'author:Ann'));
    expect(a.shelf[it.gallery.key]!.categories, [cat.id]);
    expect([for (final c in await a.shelf.chaptersOf(it.gallery.key)) c.id], ['Chapter 1', 'Chapter 2']);
    expect(a.shelf.updates, isEmpty);
    expect((await a.library.pages(it.chapters.first)), hasLength(2));

    // The chapter's details are in its archive, beside its pages exactly as they were.
    final zip = ZipDecoder().decodeBytes(File(it.chapters.first.path).readAsBytesSync(), verify: true);
    expect([for (final f in zip.files) f.name], ['page 1.png', 'page 2.png', 'ComicInfo.xml', 'info.json']);
    expect(zip.findFile('page 2.png')!.content, png(2));
    expect((jsonDecode(utf8.decode(zip.findFile('info.json')!.content)) as Map)['chapter'], 'Chapter 1');
  });

  test('comics marked right to left open that way, and the reader can still change it', () async {
    const marked = '<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>';
    cbz(mine('Marked/Chapter 1.cbz'), pages: 2, comicInfo: marked);
    cbz(mine('Marked/Chapter 2.cbz'), pages: 2, comicInfo: marked);
    cbz(mine('Single.cbz'), pages: 2, comicInfo: marked);
    cbz(mine('Plain.cbz'), pages: 2, comicInfo: '<ComicInfo><Manga>No</Manga></ComicInfo>');
    await a.localImport.start(await look(['Marked', 'Single.cbz', 'Plain.cbz']));
    expect(a.settings.modeFor(item('Marked').chapters.first.gallery), 'rtl');
    expect(a.settings.modeFor(item('Plain').gallery), 'ltr');
    final single = item('Single').gallery;
    expect(a.settings.modeFor(single), 'rtl');
    a.settings.pickMode(single, 'vertical');
    expect(a.settings.modeFor(single), 'vertical');
    expect(a.settings.s('reader.mode'), 'ltr', reason: 'the default stays');
  });

  test('reading stays with a title that is moved and renamed in the library folder', () async {
    cbz(mine('Akira.cbz'), pages: 5);
    await a.localImport.start(await look(['Akira.cbz']));
    a.history.record(item('Akira').gallery, 3);
    final to = p.join(a.root, 'elsewhere', 'other.cbz');
    Directory(p.dirname(to)).createSync();
    File(item('Akira').path).renameSync(to);
    await close(a);
    a = await open();
    final it = item('Akira');
    await a.history.loadSeries(it.gallery.seriesKey);
    expect((it.path, a.history.of(it.gallery)?.page), (to, 3));
  });

  test('importing more chapters adds only the new ones to the series, and does not announce them', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    final key = item('S').gallery.key;
    cbz(mine('S/Chapter 3.cbz'));
    images(mine('S/Chapter 2'), 1);
    final plan = await look(['S']);
    expect((plan.works.single.into, plan.works.single.there), (key, 1));
    await a.localImport.start(plan);
    expect([for (final c in item('S').chapters) c.gallery.chapter], ['Chapter 1', 'Chapter 2', 'Chapter 3']);
    expect(item('S').gallery.key, key);
    expect([for (final c in await a.shelf.chaptersOf(key)) c.number], [1, 2, 3]);
    expect(a.shelf.updates, isEmpty);

    final again = await look(['S']);
    expect(again.works.single.nothingNew, isTrue);
    expect(again.chosen, isEmpty);
  });

  test('what is in the library is known even right after a start, before its folder was read', () async {
    cbz(mine('S/Chapter 1.cbz'));
    cbz(mine('One.cbz'));
    await a.localImport.start(await look(['S', 'One.cbz']));
    await close(a);
    a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null));
    final starting = a.start();
    final again = await look(['S', 'One.cbz']);
    expect([for (final w in again.works) w.nothingNew], [true, true]);
    await starting;
  });

  test('a new chapter with a number the series has goes in without it, so neither hides the other', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    cbz(mine('more/S - Chapter 1 extra.cbz'));
    final plan = await look(['more/S - Chapter 1 extra.cbz']);
    plan.putInto(plan.works.single, item('S'));
    await a.localImport.start(plan);
    expect([for (final e in a.chapters.shown(item('S').gallery)) e.chapter.number], [1, null]);
  });

  test('two titles added to the same series in one import both keep their chapters in it', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    cbz(mine('Akira/Chapter 2.cbz'));
    cbz(mine('Domu/Chapter 3.cbz'));
    final plan = await look(['Akira', 'Domu']);
    expect([for (final w in plan.works) w.work.series], [true, true]);
    for (final w in plan.works) {
      plan.putInto(w, item('S'));
    }
    final run = await a.localImport.start(plan);
    expect((run.imported, run.failed.length), (2, 0));
    final info = jsonDecode(File(p.join(item('S').path, 'info.json')).readAsStringSync()) as Map;
    expect([for (final c in info['chapters'] as List) (c as Map)['number']], [1, 2, 3]);
    expect(await a.shelf.chaptersOf(item('S').gallery.key), hasLength(3));
  });

  test('a series can be split into titles, and titles joined into a series', () async {
    cbz(mine('x/Akira.cbz'));
    cbz(mine('x/Domu.cbz'));
    final plan = await look(['x']);
    expect([for (final w in plan.works) w.work.series], [false, false]);
    plan.join([...plan.works], 'Otomo');
    expect((plan.works.single.title, plan.works.single.count), ('Otomo', 2));
    plan.split(plan.works.single);
    expect([for (final w in plan.works) w.title], ['Akira', 'Domu']);
    plan.rename(plan.works.first, 'AKIRA');
    plan.toggle(plan.works.last);
    await a.localImport.start(plan);
    expect([for (final i in a.library.items) i.gallery.title], ['AKIRA']);
  });

  test('stopping leaves the finished titles and nothing of the one being copied', () async {
    images(mine('one'), 2);
    images(mine('two/Chapter 1'), 2);
    images(mine('two/Chapter 2'), 2);
    final plan = await look(['one', 'two']);
    a.localImport.addListener(() {
      final r = a.localImport.run;
      if (r != null && r.title == 'two' && r.progress! > .5) r.stop.stop();
    });
    final run = await a.localImport.start(plan);
    expect((run.imported, run.done), (1, 1));
    final home = p.relative(item('one').path, from: a.root);
    expect(library(), [for (final x in ['1.png', '2.png', 'info.json']) p.join(home, x)]);
    expect(Directory(p.join(a.root, 'local')).listSync(), hasLength(1), reason: 'the folder begun for the second is gone too');
    expect([for (final e in a.shelf.entries.values) e.gallery.title], ['one']);
  });

  test('stopping while chapters are added leaves the series as it was', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    final before = listing(a.root);
    cbz(mine('S/Chapter 2.cbz'));
    images(mine('S/Chapter 3'), 3);
    final plan = await look(['S']);
    a.localImport.addListener(() {
      final r = a.localImport.run;
      if (r != null && r.progress! > .5) r.stop.stop();
    });
    await a.localImport.start(plan);
    expect(listing(a.root), before);
  });

  test('a title that fails says so and the others still come in', () async {
    images(mine('bad'), 1);
    images(mine('good'), 1);
    final plan = await look(['bad', 'good']);
    File(mine('bad/1.png')).deleteSync();
    Directory(mine('bad')).deleteSync();
    final run = await a.localImport.start(plan);
    expect((run.imported, run.failed.single.name), (1, 'bad'));
    expect([for (final i in a.library.items) i.gallery.title], ['good']);
    expect(a.localImport.run, same(run), reason: 'kept until the user has seen it');
    a.localImport.dismiss();
    expect(a.localImport.run, isNull);
  });

  test('a full disk stops the import: what came in stays, and what is next is not tried', () async {
    for (final x in ['a', 'b', 'c']) {
      images(mine(x), 1);
    }
    final plan = await look(['a', 'b', 'c']);
    final disk = _FullDisk(mine('b'));
    final run = await IOOverrides.runWithIOOverrides(() => a.localImport.start(plan), disk);
    expect((run.imported, disk.refused), (1, 1));
    expect(run.failed.single, (name: 'b', why: 'The disk is full'));
    expect([for (final i in a.library.items) i.gallery.title], ['a']);
    expect(library().where((x) => !x.contains('a [')), isEmpty, reason: 'nothing of b or c');
  });

  test('a library folder Hon may not write to fails with its name', () async {
    images(mine('one'), 1);
    Directory(a.root).createSync(recursive: true);
    Process.runSync('chmod', ['555', a.root]);
    addTearDown(() => Process.runSync('chmod', ['755', a.root]));
    final run = await a.localImport.start(await look(['one']));
    expect(run.imported, 0);
    expect(run.failed.single.why, allOf(contains('denied'), contains(p.join(a.root, 'local'))));
    expect(library(), isEmpty);
    Process.runSync('chmod', ['755', a.root]);
  }, skip: Platform.isWindows ? 'POSIX permissions' : null);

  test('what a crash left half copied is gone on the next start, and nothing else', () async {
    images(mine('kept'), 1);
    await a.localImport.start(await look(['kept']));
    final before = listing(a.root);
    final folder = Directory(p.join(a.root, 'local', 'half'))..createSync();
    File(p.join(folder.path, '.incomplete')).writeAsStringSync('import');
    File(p.join(folder.path, '1.png')).writeAsBytesSync(png(1));
    final part = File(p.join(a.root, 'local', 'x.cbz.part'))..writeAsStringSync('half');
    a.localImport.inbox.createSync(recursive: true);
    File(p.join(a.cacheDir, 'unfinished-writes')).writeAsStringSync('${folder.path}\n${part.path}\n${item('kept').path}\n');
    await close(a);
    a = await open();
    expect(listing(a.root), before);
    expect(a.localImport.inbox.existsSync(), isFalse);
    expect(File(p.join(a.cacheDir, 'unfinished-writes')).existsSync(), isFalse);
  });

  test("a phone picker's copies are dropped once imported", () async {
    final inbox = a.localImport.inbox..createSync(recursive: true);
    cbz(p.join(inbox.path, 'Akira.cbz'));
    images(p.join(inbox.path, 'Domu'), 2);
    final plan = await a.localImport.look((paths: [p.join(inbox.path, 'Akira.cbz'), p.join(inbox.path, 'Domu')], skipped: const ['x.cbr']));
    expect(plan.refused.single, (name: 'x.cbr', why: "CBR files aren't supported"));
    expect((await a.localImport.start(plan)).imported, 2);
    expect(inbox.existsSync(), isFalse);
  });

  test("a phone picker's copy becomes the title's file, without a second copy of it", () async {
    final inbox = a.localImport.inbox..createSync(recursive: true);
    final archive = p.join(inbox.path, 'Akira.cbz'), page = p.join(inbox.path, 'Domu', '1.png');
    cbz(archive, pages: 3, comment: 'x' * 900);
    images(p.dirname(page), 1);
    String inode(String path) => (Process.runSync('stat', [if (Platform.isMacOS) '-f' else '-c', '%i', path]).stdout as String).trim();
    final was = (inode(archive), inode(page));
    await a.localImport.start(await a.localImport.look((paths: [archive, p.dirname(page)], skipped: const [])));
    expect((inode(item('Akira').path), inode(p.join(item('Domu').path, '1.png'))), was);
    final zip = ZipDecoder().decodeBytes(File(item('Akira').path).readAsBytesSync(), verify: true);
    expect([for (final f in zip.files) f.name], ['page 1.png', 'page 2.png', 'page 3.png', 'info.json']);
    expect(zip.findFile('page 3.png')!.content, png(3));
  }, skip: Platform.isWindows ? 'inodes' : null);

  test("titles whose files are there but aren't in the library, as after a crash, come in without a copy", () async {
    cbz(mine('S/Chapter 1.cbz'));
    cbz(mine('S/Chapter 2.cbz'));
    cbz(mine('Akira.cbz'), pages: 3);
    await a.localImport.start(await look(['S', 'Akira.cbz']));
    final files = library(), keys = {...a.shelf.entries.keys};
    keys.forEach(a.shelf.remove);
    final plan = await look(['S', 'Akira.cbz']);
    expect([for (final w in plan.works) (w.nothingNew, w.on, w.bytes)], [(false, true, 0), (false, true, 0)]);
    final run = await a.localImport.start(plan);
    expect((run.imported, run.failed.length), (2, 0));
    expect(a.shelf.entries.keys.toSet(), keys);
    expect(library(), files);
    expect([for (final w in (await look(['S', 'Akira.cbz'])).works) w.nothingNew], [true, true]);
  });

  test('a series deleted while chapters are being added to it goes with them', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    images(mine('S/Chapter 2'), 5);
    final plan = await look(['S']);
    Future<void>? deleting;
    a.localImport.addListener(() {
      if ((a.localImport.run?.copied ?? 0) > 0) deleting ??= a.deleteFiles([item('S')]).now();
    });
    await a.localImport.start(plan);
    expect(deleting, isNotNull);
    await deleting;
    await a.library.scan();
    expect(a.library.items, isEmpty);
    expect(library(), isEmpty);
  });

  test('a series deleted after it was picked to add to is made again from what was chosen', () async {
    cbz(mine('S/Chapter 1.cbz'));
    await a.localImport.start(await look(['S']));
    cbz(mine('S/Chapter 2.cbz'));
    final plan = await look(['S']);
    a.deleteFiles([item('S')]);
    expect((await a.localImport.start(plan)).failed, isEmpty);
    expect([for (final c in item('S').chapters) c.gallery.chapter], ['Chapter 1', 'Chapter 2']);
  });

  test("the search for titles ends when it's stopped, and says how far it got", () async {
    for (final x in ['Akira', 'Domu', 'Memories']) {
      cbz(mine('many/$x.cbz'));
    }
    final stop = Stop(), heard = <int>[];
    final search = a.localImport.look((paths: [mine('many')], skipped: const []), stop: stop, onFiles: (n) {
      heard.add(n);
      stop.stop();
    });
    await expectLater(search, throwsA(isA<Stopped>()));
    expect(heard, [1]);
  });

  test('a search that was stopped has let go of the files', () async {
    for (var i = 0; i < 40; i++) {
      cbz(mine('many/$i.cbz'), pages: 200);
    }
    String? open() => [
          for (final f in Directory('/proc/self/fd').listSync(followLinks: false))
            if (f is Link) _target(f)
        ].where((x) => x.startsWith(mine('many'))).firstOrNull;
    for (var round = 0; round < 40; round++) {
      final stop = Stop();
      final search = findWorks([mine('many')], stop: stop);
      search.ignore();
      await Future<void>.delayed(Duration(milliseconds: 2 + round));
      stop.stop();
      await search.then((_) {}, onError: (_) {});
      expect(open(), isNull, reason: 'round $round');
    }
  }, skip: Platform.isLinux ? false : 'reads /proc');

  test('a search that breaks fails with something the page can show', () async {
    await expectLater(findWorks(<Object>[5].cast<String>()), throwsException);
  });

  test("what can't be imported is said in the user's language", () async {
    setLanguage('es-419');
    addTearDown(() => setLanguage('en'));
    File(mine('x/Old.pdf'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('%PDF');
    final found = await findWorks([mine('x')]);
    expect(found.refused.first.why, 'Los archivos PDF no son compatibles');
  });

  test('titles already in the library folder are not copied, and keep their reading', () async {
    cbz(p.join(a.root, 'dropped', 'Akira.cbz'), pages: 3);
    for (final n in [1, 2]) {
      images(p.join(a.root, 'dropped', 'Saga', 'Chapter $n'), 1);
    }
    await a.library.scan();
    expect(a.library.items, hasLength(3), reason: 'without details each chapter is a title of its own');
    a.history.record(item('Akira').gallery, 1);
    final plan = await a.localImport.look((paths: [p.join(a.root, 'dropped')], skipped: const []));
    await a.localImport.start(plan);
    expect(library().where((x) => !x.endsWith('info.json')), [for (final x in ['Akira.cbz', 'Saga/Chapter 1/1.png', 'Saga/Chapter 2/1.png']) p.joinAll(['dropped', ...x.split('/')])]);
    expect(a.history.of(item('Akira').gallery)?.page, 1);
    expect(item('Saga').chapters, hasLength(2));
    expect(a.shelf.entries, hasLength(2));
    final again = await a.localImport.look((paths: [a.root], skipped: const []));
    expect(again.chosen, isEmpty);
  });

  test('an archive given its details where it is can be tidied up after a crash', () async {
    final archive = p.join(a.root, 'dropped', 'Akira.cbz');
    cbz(archive);
    await a.library.scan();
    final plan = await a.localImport.look((paths: [archive], skipped: const []));
    final journal = _Journal(p.join(a.cacheDir, 'unfinished-writes'));
    await IOOverrides.runWithIOOverrides(() => a.localImport.start(plan), journal);
    expect(journal.said, {'$archive.part'});
    expect(File(journal.path).existsSync(), isFalse);
  });

  test("Hon's own downloads from another library stay what they are", () async {
    final s = Gallery(source: 'site', id: '9', title: 'Theirs', kind: 'series', chapters: const [Chapter(id: 'c1', title: 'One', number: 1), Chapter(id: 'c2', title: 'Two', number: 2)]);
    cbz(mine('Theirs/001.cbz'), info: s.chapterOf(s.chapters[0].withPages(1)).encode());
    File(mine('Theirs/info.json')).writeAsStringSync(s.encode());
    await a.localImport.start(await look(['Theirs']));
    expect(a.library.byKey.keys, unorderedEquals(['site:9', 'site:9#c1']));
    expect((await look(['Theirs'])).chosen, isEmpty);
  });

  group('details put in an archive', () {
    Future<Archive> copied(String name) async {
      final to = p.join(dir.path, 'out.cbz');
      await copyArchive(mine(name), to, info: '{"id":"x"}', stop: Stop());
      expect(archiveContents(to).info, '{"id":"x"}');
      return ZipDecoder().decodeBytes(File(to).readAsBytesSync(), verify: true);
    }

    test('one with a comment at its end', () async {
      cbz(mine('c.cbz'), pages: 2, comment: 'made by a tool');
      expect([for (final f in (await copied('c.cbz')).files) f.name], ['page 1.png', 'page 2.png', 'info.json']);
    });

    test("one with another tool's info.json gets Hon's instead", () async {
      cbz(mine('c.cbz'), pages: 2, info: '["theirs"]');
      final z = await copied('c.cbz');
      expect([for (final f in z.files) f.name], ['page 1.png', 'page 2.png', 'info.json']);
      expect(z.findFile('page 1.png')!.content, png(1));
    });
  });
}
