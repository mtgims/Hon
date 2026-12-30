import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/library_index.dart';
import 'package:hon/core/models.dart';
import 'package:path/path.dart' as p;

import 'library_scan_test.dart' show saveChapter, saveSeries;
import 'library_screen_test.dart' as l;

const _png = [0x89, 0x50, 0x4E, 0x47];
final _old = DateTime(2024, 5, 1, 12);

void main() {
  late Directory dir;
  late String root, file;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp();
    root = p.join(dir.path, 'lib');
    file = p.join(dir.path, 'cache', 'library-index.db');
    await Directory(root).create();
  });
  tearDown(() => dir.delete(recursive: true));

  /// A new run of Hon on the same folder, and the titles it showed each time they changed.
  (Library, LibraryIndex, List<List<String>>) run({String? at}) {
    final index = LibraryIndex(file), lib = Library(() => at ?? root, index: index), shown = <List<String>>[];
    lib.addListener(() => shown.add([for (final i in lib.items) i.gallery.title]..sort()));
    return (lib, index, shown);
  }

  Future<Library> scanned({String? at}) async {
    final (lib, index, _) = run(at: at);
    await lib.scan();
    await index.idle;
    return lib;
  }

  void archive(String name, {String? title, DateTime? modified}) {
    final z = Archive()..addFile(ArchiveFile.bytes('001.png', _png));
    if (title != null) z.addFile(ArchiveFile.noCompress('info.json', 0, utf8.encode(Gallery(source: 'fake', id: name, title: title).encode())));
    final f = File(p.join(root, name))..writeAsBytesSync(ZipEncoder().encode(z));
    f.setLastModifiedSync(modified ?? _old);
  }

  void folder(String name, {String? title, int pages = 1}) {
    final d = Directory(p.join(root, name))..createSync(recursive: true);
    if (title != null) File(p.join(d.path, 'info.json')).writeAsStringSync(Gallery(source: 'fake', id: name, title: title).encode());
    for (var i = 1; i <= pages; i++) {
      File(p.join(d.path, '00$i.png')).writeAsBytesSync(_png);
    }
  }

  List<Object?> all(Library lib) {
    Object? of(LibraryItem i) =>
        [i.path, i.added.toIso8601String(), i.gallery.encode(), i.first?.name, i.first?.header, i.first?.modified, i.art?.path, [for (final c in i.chapters) of(c)]];
    return [for (final i in lib.items) of(i), lib.byKey.keys.toSet()];
  }

  test('the next start shows the library as it was at once, then what changed since', () async {
    archive('a.cbz', title: 'Alpha');
    archive('b.cbz', title: 'Beta');
    await scanned();
    File(p.join(root, 'a.cbz')).deleteSync();
    archive('c.cbz', title: 'Gamma');

    final (lib, index, shown) = run();
    await lib.scan();
    await index.idle;
    expect(shown, [
      ['Alpha', 'Beta'],
      ['Beta', 'Gamma'],
    ]);
  });

  test('titles from the index are the same as read from the folder', () async {
    final s = l.series('s', 'Series', chapters: 4)..tags = [const Tag('genre', 'action')];
    final home = await saveSeries(root, s);
    File(p.join(home, 'cover.png')).writeAsBytesSync(_png);
    folder('With details', title: 'Named');
    folder('Without details', pages: 3);
    folder(p.join('Outer', 'Inner'), pages: 2);
    archive('named.cbz', title: 'In an archive');
    archive('plain.zip');
    await scanned();

    final (again, _, shown) = run();
    await again.scan();
    final fresh = Library(() => root);
    await fresh.scan();
    expect(again.items, hasLength(6));
    expect(shown.first, ['In an archive', 'Inner', 'Named', 'Series', 'Without details', 'plain']);
    expect(all(again), all(fresh));
    expect(again.items.firstWhere((i) => i.isSeries).chapters.first.gallery.tags, same(again.items.firstWhere((i) => i.isSeries).gallery.tags));
  });

  test("a start doesn't open files that look the same; a rescan opens them all", () async {
    archive('a.cbz', title: 'Alpha');
    await scanned();
    archive('a.cbz', title: 'Omega');

    final (lib, index, shown) = run();
    await lib.scan();
    expect(shown, [
      ['Alpha'],
    ]);
    await lib.rescan();
    await index.idle;
    expect(shown.last, ['Omega']);
    expect((await scanned()).items.single.gallery.title, 'Omega');
  });

  test('a library read by several isolates at once is whole and in order', () async {
    for (var i = 0; i < 150; i++) {
      archive('$i.cbz', title: 'Title $i', modified: _old.subtract(Duration(minutes: i)));
    }
    final titles = [for (var i = 0; i < 150; i++) 'Title $i'];
    expect((await scanned()).items.map((i) => i.gallery.title), titles);
    expect((await scanned()).items.map((i) => i.gallery.title), titles);
  });

  test('a file written moments before it was read is opened again by the next start', () async {
    final now = DateTime.now();
    archive('a.cbz', title: 'Alpha', modified: now);
    await scanned();
    archive('a.cbz', title: 'Omega', modified: now);
    expect((await scanned()).items.single.gallery.title, 'Omega');
  });

  test('a title deleted in Hon is not shown by the next start', () async {
    final a = l.series('a', 'Alpha', chapters: 3);
    await saveSeries(root, a);
    archive('b.cbz', title: 'Beta');
    final (lib, index, _) = run();
    await lib.scan();
    await lib.delete(lib.byKey[a.key]!);
    await index.idle;

    final (next, _, shown) = run();
    await next.scan();
    expect(shown, [
      ['Beta'],
    ]);
  });

  test("a damaged index, or a file that isn't one, is made again from the folder", () async {
    archive('a.cbz', title: 'Alpha');
    await scanned();
    for (final bytes in [List.filled(5000, 7), File(file).readAsBytesSync().sublist(0, 4096) + List.filled(4096, 9)]) {
      File(file).writeAsBytesSync(bytes);
      expect((await scanned()).items.single.gallery.title, 'Alpha');
      final (lib, _, shown) = run();
      await lib.scan();
      expect(shown, [
        ['Alpha'],
      ]);
      expect(lib.items, hasLength(1));
    }
  });

  test("a folder that isn't there keeps its titles, and is known again once it's back", () async {
    archive('a.cbz', title: 'Alpha');
    await scanned();
    final away = Directory(root).renameSync('$root-away');
    final lib = await scanned();
    expect((lib.items.single.gallery.title, lib.away), ('Alpha', Away.missing));
    away.renameSync(root);
    archive('a.cbz', title: 'Omega'); // looks the same, so it shows only if it's opened again
    expect((await scanned()).items.single.gallery.title, 'Alpha');
  });

  test("another library folder doesn't show the last one's titles", () async {
    archive('a.cbz', title: 'Alpha');
    await scanned();
    final other = Directory(p.join(dir.path, 'other'))..createSync();
    final (lib, _, shown) = run(at: other.path);
    await lib.scan();
    expect(shown, isEmpty);
  });

  for (final seed in [1, 2, 3]) {
    test('after any changes, a kept library and a new start hold what a first scan finds ($seed)', () async {
      final r = Random(seed);
      final all4 = [for (final id in 'abcd'.split('')) l.series(id, 'Series $id', chapters: 6)];
      final (kept, index, _) = run();
      await kept.scan();
      for (var round = 0; round < 8; round++) {
        // File times may move in steps of up to 16 ms.
        await Future<void>.delayed(const Duration(milliseconds: 40));
        for (var i = 0; i < 4; i++) {
          final s = all4[r.nextInt(4)], home = p.join(root, s.id), n = r.nextInt(6);
          final chapter = p.join(home, '${n + 1}'.padLeft(3, '0'));
          switch (r.nextInt(9)) {
            case 0:
              if (!Directory(home).existsSync()) await saveSeries(root, s, chapters: 1 + r.nextInt(3));
            case 1:
              if (Directory(home).existsSync() && !Directory(chapter).existsSync()) await saveChapter(home, s, s.chapters[n]);
            case 2:
              if (Directory(chapter).existsSync()) Directory(chapter).deleteSync(recursive: true);
            case 3:
              if (Directory(home).existsSync()) Directory(home).deleteSync(recursive: true);
            case 4:
              archive('z$n.cbz', title: 'Archive $round', modified: _old.add(Duration(minutes: round)));
            case 5:
              final f = File(p.join(root, 'z$n.cbz'));
              if (f.existsSync()) f.deleteSync();
            case 6:
              // No longer a series: its chapters are titles of their own.
              final f = File(p.join(home, 'info.json'));
              if (f.existsSync()) f.deleteSync();
            case 7:
              folder('Loose $n', title: r.nextBool() ? 'Loose $round' : null, pages: 1 + r.nextInt(3));
            case 8:
              if (Directory(home).existsSync()) File(p.join(home, 'cover.png')).writeAsBytesSync(_png);
          }
        }
        await kept.scan();
        await index.idle;
        final fresh = Library(() => root);
        await fresh.scan();
        expect(all(kept), all(fresh), reason: 'round $round, kept');
        expect(all(await scanned()), all(fresh), reason: 'round $round, a new start');
      }
    });
  }
}
