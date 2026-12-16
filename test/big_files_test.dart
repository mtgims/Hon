import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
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

  test('page turns while reading don\'t each rewrite history; closing the reader saves soon', () async {
    final h = history(), s = series('1'), c = s.chapterOf(s.chapters.first);
    Future<int> saved() async {
      final again = history();
      await again.load();
      return again.entries[c.key]!.page;
    }

    h.record(c, 0);
    await h.file.flush();
    for (var page = 1; page <= 4; page++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      h.record(c, page, quiet: true);
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(await saved(), 0, reason: 'nothing written while pages turn');
    h.settle();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(await saved(), 4);
  });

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

  test('history warmed for saving from its file saves the same, with what changed meanwhile', () async {
    final h = history(), a = series('1', chapters: 4), b = series('2');
    for (final c in [...a.chapters, ...b.chapters]) {
      h.record((c.id.endsWith('1') ? b : a).chapterOf(c), 5);
    }
    h.record(a.chapterOf(a.chapters[2]), 7, quiet: true); // marks nothing, but moves it
    await h.file.flush();
    await h.file.file.copy(p.join(dir.path, 'cold.json'));

    Future<String> afterChange(History x, {required bool warm}) async {
      await x.load();
      final w = warm ? x.warmSave() : null;
      x.record(a.chapterOf(a.chapters[1]), 9); // read while it warms
      await w;
      x.record(b.chapterOf(b.chapters[2]), 3);
      await x.file.flush();
      return (await x.file.file.readAsString()).replaceAll(RegExp(r'"at":"[^"]*"'), '"at":""');
    }

    final warm = await afterChange(history(), warm: true);
    final cold = await afterChange(History(JsonFile(p.join(dir.path, 'cold.json')), Settings()), warm: false);
    expect(warm, cold);
    expect(warm, contains('"page":9'));
  });

  test('the library warmed for saving from its file saves the same, with titles changed meanwhile', () async {
    final s = Shelf(JsonFile(p.join(dir.path, 'library.json')));
    for (var i = 0; i < 5; i++) {
      s.add(series('$i'));
    }
    await s.file!.flush();
    await s.file!.file.copy(p.join(dir.path, 'cold.json'));

    Future<String> afterChange(Shelf x, {required bool warm}) async {
      await x.load();
      x.refresh(series('2')..title = 'Renamed'); // before the warm-up reads the file
      if (warm) await x.warmSave();
      x.add(series('9'));
      await x.file!.flush();
      return x.file!.file.readAsString();
    }

    final warm = await afterChange(Shelf(JsonFile(p.join(dir.path, 'library.json'))), warm: true);
    final cold = await afterChange(Shelf(JsonFile(p.join(dir.path, 'cold.json'))), warm: false);
    expect(warm.replaceAll(RegExp(r'"added":"[^"]*"'), ''), cold.replaceAll(RegExp(r'"added":"[^"]*"'), ''));
    expect(warm, contains('Renamed'));
  });

  // A chapter opened while the library was scanned saved history before the warm-up was even
  // asked for: every entry encoded at once on the UI thread.
  test('history saved while Hon is still starting waits for the warm-up', () async {
    final a = await App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    final starting = a.start();
    expect(a.history.file.waitFor, isNotNull, reason: 'saves during the scan wait too');
    await starting;
    await a.history.file.waitFor;
  });

  test('a save during the warm-up waits for it, and keeps what changed', () async {
    final f = JsonFile(p.join(dir.path, 'x.json')), ready = Completer<void>();
    f.waitFor = ready.future;
    f.schedule(() => {'a': 1});
    final writing = f.flush();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(f.file.existsSync(), isFalse, reason: 'written before the warm-up was done');
    ready.complete();
    await writing;
    expect(jsonDecode(f.file.readAsStringSync()), {'a': 1});

    final s = Shelf(JsonFile(p.join(dir.path, 'library.json')));
    s.add(series('1'));
    await s.file!.flush();
    final x = Shelf(JsonFile(p.join(dir.path, 'library.json')));
    await x.load();
    final w = x.warmSave();
    expect(x.file!.waitFor, isNotNull);
    x.add(series('new'));
    await x.file!.flush();
    expect(await x.file!.file.readAsString(), contains('Series new'));
    await w;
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

  test('a chapter read before and being read again is saved as read, and only that one says so', () async {
    final h = history(), s = series('1');
    Gallery c(int i) => s.chapterOf(s.chapters[i])..pages = 10;
    h
      ..record(c(0), 9)
      ..record(c(1), 9)
      ..record(c(1), 2)
      ..record(c(2), 2);
    await h.file.flush();
    final saved = jsonDecode(await File(p.join(dir.path, 'history.json')).readAsString()) as List;
    expect([for (final e in saved) e['read']], [null, true, null]);
    final again = history();
    await again.load();
    expect([for (var i = 0; i < 3; i++) again.finished(c(i))], [true, true, false]);
    expect(again.entries[c(1).key]!.page, 2);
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
    s.categoryChanged(c);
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
    expect(File(s.file!.recovered!.keptAs).lengthSync(), greaterThan(1 << 20));
  });
}
