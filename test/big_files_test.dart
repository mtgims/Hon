import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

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

  final opened = <Db>[];
  tearDown(() async {
    for (final d in opened) {
      await d.close();
    }
    opened.clear();
  });

  Future<History> history() async {
    final db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    opened.add(db);
    final h = History(db, Settings(), json: p.join(dir.path, 'history.json'));
    await h.load();
    return h;
  }

  ResultSet sql(String q) {
    final d = sqlite3.open(p.join(dir.path, 'hon.db'), mode: OpenMode.readOnly);
    try {
      return d.select(q);
    } finally {
      d.close();
    }
  }

  test('page turns while reading don\'t each write history; closing the reader saves soon', () async {
    final h = await history(), s = series('1'), c = s.chapterOf(s.chapters.first);
    Future<int> saved() async {
      final again = await history();
      await again.load();
      return (await again.everything())[c.key]!.page;
    }

    h.record(c, 0);
    await h.db.flush();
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
    final h = await history(), s = series('1');
    for (final c in s.chapters) {
      h.record(s.chapterOf(c), 11);
    }
    h.record(series('2').chapterOf(series('2').chapters.first), 2);
    await h.db.flush();
    expect(sql('SELECT key FROM series').map((r) => r['key']), unorderedEquals(['site:1', 'site:2']));
    expect(sql("SELECT count(*) AS n FROM history WHERE gallery IS NOT NULL").first['n'], 0, reason: 'chapters carry no details of their own');

    final again = await history();
    await again.load();
    expect((await again.everything()).keys, (await h.everything()).keys);
    final back = await again.entriesIn('site:1');
    for (final c in s.chapters) {
      final g = s.chapterOf(c);
      expect(jsonEncode(back[g.key]!.gallery.toJson()), jsonEncode(g.toJson()));
      expect(back[g.key]!.page, 11);
    }
    expect(again.finished(s.chapterOf(s.chapters.last)), isTrue);
  });

  test('history from before, with every chapter in full, is brought in', () async {
    final s = series('1');
    await File(p.join(dir.path, 'history.json')).writeAsString(jsonEncode([
      for (final c in s.chapters) {'gallery': s.chapterOf(c).toJson(), 'page': 3, 'at': '2026-12-01T10:00:00.000', 'marked': c.id == 'c1'}
    ]));
    final h = await history();
    await h.load();
    expect((await h.everything()).length, 3);
    expect((await h.entriesIn('site:1'))['site:1#c2']!.gallery.description, s.description);
    expect((await h.everything())['site:1#c1']!.marked, isTrue);
  });

  test('a chapter read before and being read again is saved as read, and only that one says so', () async {
    final h = await history(), s = series('1');
    Gallery c(int i) => s.chapterOf(s.chapters[i])..pages = 10;
    h
      ..record(c(0), 9)
      ..record(c(1), 9)
      ..record(c(1), 2)
      ..record(c(2), 2);
    await h.db.flush();
    expect([for (final r in sql('SELECT read FROM history ORDER BY chapter')) r['read']], [0, 1, 0]);
    final again = await history();
    await again.load();
    expect(again.finished(c(0)), isFalse, reason: 'not known until the series is read from hon.db');
    await again.loadSeries(s.seriesKey);
    expect([for (var i = 0; i < 3; i++) again.finished(c(i))], [true, true, false]);
    expect((await again.everything())[c(1).key]!.page, 2);
  });

  test('a series\' version changes only when its own reading does', () {
    final h = History.memory(Settings()), a = series('1'), b = series('2');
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

  Future<Shelf> shelf({String? json}) async {
    final db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    opened.add(db);
    return Shelf(db: db, json: json);
  }

  test('a big library and history load the same as small ones', () async {
    // One database for both, as the app has.
    final db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    opened.add(db);
    final s = Shelf(db: db), h = History(db, Settings());
    await s.load();
    await h.load();
    final c = s.addCategory('Long');
    for (var i = 0; i < 300; i++) {
      final g = series('$i', chapters: 40);
      s.add(g, categories: [if (i.isEven) c.id]);
      for (final ch in g.chapters.take(20)) {
        h.record(g.chapterOf(ch), 5);
      }
    }
    final exported = jsonEncode(await s.exportJson()), read = (await h.everything()).length;
    await db.close();

    final db2 = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    opened.add(db2);
    final s2 = Shelf(db: db2), h2 = History(db2, Settings());
    await s2.load();
    await h2.load();
    expect(jsonEncode(await s2.exportJson()), exported);
    expect((await h2.everything()).length, read);
    expect((await h2.entriesIn('site:299')).values.first.gallery.title, 'Series 299');
    expect(await s2.chaptersOf('site:299'), hasLength(40));

    // A change after the first save still writes everything right.
    s2.add(series('new'));
    s2.categoryChanged(c);
    await s2.db.flush();
    final s3 = await shelf();
    await s3.load();
    expect(s3.entries.length, 301);
  });

  test('a big library.json that doesn\'t read is set aside when brought in', () async {
    final path = p.join(dir.path, 'library.json');
    await File(path).writeAsString('{"entries": [${'1,' * (1 << 20)}');
    final s = await shelf(json: path);
    await s.load();
    expect(s.entries, isEmpty);
    final kept = dir.listSync().singleWhere((f) => p.basename(f.path).startsWith('library.json.damaged-'));
    expect(File(kept.path).lengthSync(), greaterThan(1 << 20));
  });
}
