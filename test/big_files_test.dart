import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/store.dart';
import 'package:path/path.dart' as p;

Gallery series(String id, {int chapters = 3}) => Gallery(
    source: 'site',
    id: id,
    title: 'Series $id',
    thumb: 'https://img.example/$id.webp',
    description: 'What happens in $id. ' * 20,
    kind: 'series',
    tags: [const Tag('artist', 'someone'), Tag('tag', 'genre$id')],
    chapters: [for (var c = 1; c <= chapters; c++) Chapter(id: 'c$c', title: 'Chapter $c', number: c.toDouble(), pages: 12, posted: DateTime.utc(2026, 1, c))]);

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('big'));
  tearDown(() async => dir.delete(recursive: true));

  History history() => History(JsonFile(p.join(dir.path, 'history.json')), Settings());

  test('history saves a series\' details once and loads every chapter with them', () async {
    final h = history(), s = series('1');
    for (final c in s.chapters) {
      h.record(s.chapterOf(c), 11);
    }
    h.record(series('2').chapterOf(series('2').chapters.first), 2);
    await h.file.flush();
    final text = await h.file.file.readAsString();
    expect('What happens in 1.'.allMatches(text).length, 20, reason: 'the description is saved once');

    final again = history();
    await again.load();
    expect(again.entries.keys, h.entries.keys);
    for (final MapEntry(:key, :value) in h.entries.entries) {
      final a = value.gallery, b = again.entries[key]!.gallery;
      expect(jsonEncode(b.toJson()), jsonEncode(a.toJson()));
      expect(again.entries[key]!.page, value.page);
    }
    expect(again.finished(s.chapterOf(s.chapters.last)), isTrue);
  });

  test('history from before, with every chapter in full, still loads', () async {
    final s = series('1');
    await File(p.join(dir.path, 'history.json')).writeAsString(jsonEncode([
      for (final c in s.chapters) {'gallery': s.chapterOf(c).toJson(), 'page': 3, 'at': '2026-12-01T10:00:00.000', 'marked': c.id == 'c1'}
    ]));
    final h = history();
    await h.load();
    expect(h.entries.length, 3);
    expect(h.entries['site:1#c2']!.gallery.description, s.description);
    expect(h.entries['site:1#c1']!.marked, isTrue);
  });

  test('a series\' version changes only when its own reading does', () {
    final h = history(), a = series('1'), b = series('2');
    final va = h.versionOf(a.seriesKey), vb = h.versionOf(b.seriesKey);
    h.record(a.chapterOf(a.chapters.first), 1);
    expect(h.versionOf(a.seriesKey), isNot(va));
    expect(h.versionOf(b.seriesKey), vb);
    final before = h.versionOf(a.seriesKey);
    h.markRead([a.chapterOf(a.chapters.first)]);
    expect(h.versionOf(a.seriesKey), isNot(before));
    final cleared = h.versionOf(b.seriesKey);
    h.clear();
    expect(h.versionOf(b.seriesKey), isNot(cleared));
  });

  test('a big library and history load on another isolate, the same as small ones', () async {
    final s = Shelf(JsonFile(p.join(dir.path, 'library.json'))), h = history();
    final c = s.addCategory('Long');
    for (var i = 0; i < 300; i++) {
      final g = series('$i', chapters: 40);
      s.add(g, categories: [if (i.isEven) c.id]);
      for (final ch in g.chapters.take(20)) {
        h.record(g.chapterOf(ch), 5);
      }
    }
    await Future.wait([s.file!.flush(), h.file.flush()]);
    expect(await s.file!.file.length(), greaterThan(1 << 20));
    expect(await h.file.file.length(), greaterThan(1 << 20));

    final s2 = Shelf(JsonFile(p.join(dir.path, 'library.json'))), h2 = history();
    await Future.wait([s2.load(), h2.load()]);
    expect(jsonEncode(s2.toJson()), jsonEncode(s.toJson()));
    expect(h2.entries.length, h.entries.length);
    expect(h2.entries.values.last.gallery.title, 'Series 299');

    // A change after the first save still writes everything right.
    s.add(series('new'));
    s.changed(c);
    await s.file!.flush();
    final s3 = Shelf(JsonFile(p.join(dir.path, 'library.json')));
    await s3.load();
    expect(s3.entries.length, 301);
  });

  test('a big unreadable library is kept aside too', () async {
    final path = p.join(dir.path, 'library.json');
    await File(path).writeAsString('{"entries": [${'1,' * (1 << 20)}');
    final s = Shelf(JsonFile(path));
    await s.load();
    expect(s.entries, isEmpty);
    expect(File('$path.corrupt').existsSync(), isTrue);
  });
}
