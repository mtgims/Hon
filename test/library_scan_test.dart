import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:path/path.dart' as p;

import 'library_screen_test.dart' as l;

/// [g] saved as Downloads lays it out: the series' info.json, one folder per chapter.
Future<String> saveSeries(String root, Gallery g, {int chapters = 3}) async {
  final home = Directory(p.join(root, g.id));
  await home.create(recursive: true);
  await File(p.join(home.path, 'info.json')).writeAsString(g.encode());
  for (final c in g.chapters.take(chapters)) {
    await saveChapter(home.path, g, c);
  }
  return home.path;
}

Future<void> saveChapter(String home, Gallery g, Chapter c) async {
  final d = Directory(p.join(home, c.id.padLeft(3, '0')));
  await d.create();
  await File(p.join(d.path, 'info.json')).writeAsString(g.chapterOf(c).encode());
  await File(p.join(d.path, '001.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
}

void main() {
  test("saved chapters hold their series' tags and description, not copies, and keep their own on disk", () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final a = l.series('a', 'Alpha', chapters: 3)
      ..tags = [const Tag('genre', 'action'), const Tag('artist', 'someone')]
      ..description = 'A long description of the series.';
    final home = await saveSeries(d.path, a);
    // One chapter saved when the series had other tags: it keeps them.
    final odd = a.chapterOf(a.chapters[2])..tags = [const Tag('genre', 'drama')];
    await File(p.join(home, '003', 'info.json')).writeAsString(odd.encode());
    final lib = Library(() => d.path);
    await lib.scan();
    final alpha = lib.items.single;
    expect(alpha.chapters, hasLength(3));
    expect(alpha.chapters[0].gallery.tags, same(alpha.gallery.tags));
    expect(alpha.chapters[1].gallery.tags, same(alpha.gallery.tags));
    expect(alpha.chapters[2].gallery.tags.map((t) => t.key), ['genre:drama']);
    expect(alpha.chapters[0].gallery.description, same(alpha.gallery.description));

    final onDisk = Gallery.decode(await File(p.join(home, '001', 'info.json')).readAsString())!;
    expect(onDisk.tags.map((t) => t.key), ['genre:action', 'artist:someone']);
    expect(onDisk.description, 'A long description of the series.');
  });

  test('a scan keeps what did not change and reads again only what did', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final a = l.series('a', 'Alpha', chapters: 5), b = l.series('b', 'Beta', chapters: 5);
    final home = await saveSeries(d.path, a);
    await saveSeries(d.path, b);
    final lib = Library(() => d.path);
    await lib.scan();
    final alpha = lib.items.firstWhere((i) => i.gallery.id == 'a'), beta = lib.items.firstWhere((i) => i.gallery.id == 'b');
    expect(alpha.chapters.map((c) => c.gallery.chapter), ['1', '2', '3']);

    await lib.scan();
    expect(lib.items.firstWhere((i) => i.gallery.id == 'a'), same(alpha));
    expect(lib.items.firstWhere((i) => i.gallery.id == 'b'), same(beta));

    // A download finishing: a new chapter folder.
    await saveChapter(home, a, a.chapters[3]);
    await lib.scan();
    final grown = lib.items.firstWhere((i) => i.gallery.id == 'a');
    expect(grown, isNot(same(alpha)));
    expect(grown.chapters.map((c) => c.gallery.chapter), ['1', '2', '3', '4']);
    for (var i = 0; i < 3; i++) {
      expect(grown.chapters[i], same(alpha.chapters[i]));
    }
    expect(lib.items.firstWhere((i) => i.gallery.id == 'b'), same(beta));
    expect(lib.byKey[a.chapterOf(a.chapters[3]).key], same(grown.chapters[3]));

    // Details changed by hand are read again.
    final first = File(p.join(home, '001', 'info.json'));
    await first.writeAsString((a.chapterOf(a.chapters.first)..title = 'Alpha, renamed by hand').encode());
    await lib.scan();
    expect(lib.items.firstWhere((i) => i.gallery.id == 'a').chapters.first.gallery.title, 'Alpha, renamed by hand');

    // One still downloading is left out until it's done.
    final part = Directory(p.join(home, '005'));
    await part.create();
    await File(p.join(part.path, '.incomplete')).writeAsString('x');
    await File(p.join(part.path, '001.png')).writeAsBytes([1]);
    await File(p.join(part.path, 'info.json')).writeAsString(a.chapterOf(a.chapters[4]).encode());
    await lib.scan();
    expect(lib.items.firstWhere((i) => i.gallery.id == 'a').chapters, hasLength(4));
    await File(p.join(part.path, '.incomplete')).delete();
    await lib.scan();
    expect(lib.items.firstWhere((i) => i.gallery.id == 'a').chapters, hasLength(5));

    // Deleting a chapter makes a new series item rather than changing the one others hold.
    final before = lib.items.firstWhere((i) => i.gallery.id == 'a');
    await lib.delete(before.chapters.last);
    expect(before.chapters, hasLength(5));
    final after = lib.items.firstWhere((i) => i.gallery.id == 'a');
    expect(after.chapters, hasLength(4));
    await lib.scan();
    expect(lib.items.firstWhere((i) => i.gallery.id == 'a'), same(after));
  });

  test('chapters come in reading order, from a first scan and after a download adds one', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    // Folder names (the ids) sort the other way from the chapter numbers.
    final g = Gallery(source: 'plain', id: 's', title: 'Series', kind: 'series', chapters: [
      for (final (id, n) in [('d', 1.0), ('c', 2.0), ('b', 3.0), ('a', 4.0)]) Chapter(id: id, title: '', number: n, pages: 1),
    ]);
    final home = await saveSeries(d.path, g);
    final lib = Library(() => d.path);
    await lib.scan();
    expect(lib.items.single.chapters.map((c) => c.gallery.chapter), ['d', 'c', 'b']);

    await saveChapter(home, g, g.chapters[3]);
    await lib.scan();
    expect(lib.items.single.chapters.map((c) => c.gallery.chapter), ['d', 'c', 'b', 'a']);
  });

  test('a scan tells the series it changed and not the others; deleting a chapter tells its series', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final a = l.series('a', 'Alpha', chapters: 5), b = l.series('b', 'Beta', chapters: 5);
    final home = await saveSeries(d.path, a);
    await saveSeries(d.path, b);
    final lib = Library(() => d.path);
    await lib.scan();
    final heard = <String>[];
    for (final g in [a, b]) {
      lib.part(g.seriesKey).addListener(() => heard.add(g.id));
    }
    var scanning = 0;
    lib.scanningPart.addListener(() => scanning++);

    await saveChapter(home, a, a.chapters[3]);
    await lib.scan(only: [home]);
    expect(heard, ['a']);
    expect(scanning, 2, reason: 'started, then ended');

    await lib.delete(lib.items.firstWhere((i) => i.gallery.id == 'b').chapters.first);
    expect(heard, ['a', 'b']);
  });

  test('a scan that finds nothing new tells no one', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final a = l.series('a', 'Alpha', chapters: 3);
    final home = await saveSeries(d.path, a, chapters: 2);
    final lib = Library(() => d.path);
    var told = 0;
    lib.addListener(() => told++);
    await lib.scan();
    expect(told, 1);
    final at = lib.generation;

    await lib.scan();
    expect((told, lib.generation), (1, at), reason: 'nothing changed on disk');
    expect(lib.scanning, isFalse);

    await saveChapter(home, a, a.chapters[2]);
    await lib.scan();
    expect(told, 2);
  });

  test('the series holding a chapter is found, and follows scans and deletes', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    final a = l.series('a', 'Alpha', chapters: 4);
    final home = await saveSeries(d.path, a, chapters: 2);
    final lib = Library(() => d.path);
    await lib.scan();
    final key3 = a.chapterOf(a.chapters[2]).key;
    expect(lib.seriesHolding(a.chapterOf(a.chapters[1]).key)?.gallery.id, 'a');
    expect(lib.seriesHolding(key3), isNull);
    expect(lib.seriesHolding(a.key), isNull);

    await saveChapter(home, a, a.chapters[2]);
    await lib.scan();
    expect(lib.seriesHolding(key3), same(lib.items.single));
    await lib.delete(lib.byKey[key3]!);
    expect(lib.seriesHolding(key3), isNull);
    expect(lib.seriesHolding(a.chapterOf(a.chapters[1]).key), same(lib.items.single));
  });

  test('details of the wrong shape list the item by its name and hide nothing else', () async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    void folder(String name, String info) {
      final dir = Directory(p.join(d.path, name))..createSync();
      File(p.join(dir.path, 'info.json')).writeAsStringSync(info);
      File(p.join(dir.path, '001.png')).writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    }

    folder('Good', Gallery(source: 'fake', id: 'g', title: 'Good one', pages: 1).encode());
    folder('Pages as text', '{"title": "x", "pages": "1"}');
    folder('A list', '[1, 2]');
    final cbz = Archive()
      ..addFile(ArchiveFile.bytes('001.png', [0x89, 0x50, 0x4E, 0x47]))
      ..addFile(ArchiveFile.bytes('info.json', utf8.encode('{"title": "x", "tags": {"artist": ["y"]}}')));
    File(p.join(d.path, 'Tags as an object.cbz')).writeAsBytesSync(ZipEncoder().encode(cbz));
    final series = Directory(p.join(d.path, 'Series'))..createSync();
    File(p.join(series.path, 'info.json')).writeAsStringSync('{"kind": "series", "chapters": "all"}');
    folder(p.join('Series', 'Chapter 1'), Gallery(source: 'fake', id: 'c', title: 'Chapter 1', pages: 1).encode());

    final lib = Library(() => d.path);
    await lib.scan();
    expect(lib.items.map((i) => i.gallery.title).toSet(), {'Good one', 'Pages as text', 'A list', 'Tags as an object', 'Chapter 1'});
  });

  testWidgets('a download finishing counts unread again only for its own series', (t) async {
    await l.start(t);
    final all = [for (var i = 0; i < 30; i++) l.series('s$i', 'Title $i', chapters: 100)];
    for (final g in all) {
      app.shelf.add(g);
    }
    app.shelf.all.sort = 'title'; // both downloaded series on screen, where they're counted
    late String home;
    await t.runAsync(() async {
      home = await saveSeries('${l.dir.path}/lib', all[0]);
      await saveSeries('${l.dir.path}/lib', all[1]);
      await app.library.scan();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();

    final unread = app.libraryRows.unreadCounted;
    await t.runAsync(() async {
      await saveChapter(home, all[0], all[0].chapters[3]);
      await app.library.scan();
    });
    await t.pumpAndSettle();
    expect(app.libraryRows.unreadCounted, lessThanOrEqualTo(unread + 1), reason: 'a scan counted unchanged series again');
  });
}
