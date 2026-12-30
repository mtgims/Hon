import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

// hon.db on a real disk: brought in from history.json, damaged, locked, unreadable, or made by a
// newer Hon.
void main() {
  late Directory dir;
  final opened = <Db>[];
  setUp(() => dir = Directory.systemTemp.createTempSync('hon-db'));
  tearDown(() async {
    for (final d in opened) {
      await d.close().catchError((Object _) {});
    }
    opened.clear();
    dir.deleteSync(recursive: true);
  });

  String path(String n) => p.join(dir.path, n);
  Future<History> history() async {
    final db = await Db.open(path('hon.db'), honSchema, retryAfter: const [Duration(milliseconds: 50)]);
    opened.add(db);
    final h = History(db, Settings(), json: path('history.json'));
    await h.load();
    return h;
  }

  Future<void> closeAll() async {
    for (final d in opened) {
      await d.close();
    }
    opened.clear();
  }

  final s = Gallery(source: 'site', id: 's', title: 'Series', kind: 'series', description: 'About it', tags: [const Tag('artist', 'bob')],
      chapters: [for (var i = 1; i <= 3; i++) Chapter(id: 'c$i', title: 'Chapter $i', number: i.toDouble(), pages: 10)]);
  Gallery ch(int i) => s.chapterOf(s.chapters[i]);

  test('history.json from before comes in whole: every reading, its gallery and its progress', () async {
    // One-shots, a series without chapters, marked, hidden and read-again entries, chapters whose
    // series details another entry carries.
    final json = File('test/fixtures/history_hard.json').readAsStringSync();
    File(path('history.json')).writeAsStringSync(json);
    final want = History.parseJson(jsonDecode(json));
    final h = await history();
    expect((await h.everything()).keys.toSet(), want.keys.toSet());
    for (final e in want.values) {
      final got = (await h.everything())[e.gallery.key]!;
      expect((got.page, got.at, got.marked, got.hidden, got.read), (e.page, e.at, e.marked, e.hidden, e.read), reason: e.gallery.key);
      final back = (await h.entriesIn(e.gallery.seriesKey))[e.gallery.key]!;
      expect(jsonEncode(back.gallery.toJson()), jsonEncode(e.gallery.toJson()), reason: e.gallery.key);
    }
    h.record(ch(0), 4);
    await h.db.flush();
    expect(File(path('history.json')).readAsStringSync(), json, reason: 'history.json is left as it was');
  });

  test('what was read survives a restart', () async {
    var h = await history();
    h
      ..record(ch(0), 9)
      ..record(ch(1), 3)
      ..markRead([ch(2)]);
    final hidden = await h.hide(s.seriesKey);
    expect(hidden, isNotEmpty);
    await closeAll();
    h = await history();
    expect({for (final e in (await h.everything()).values) e.key: (e.page, e.marked, e.hidden)},
        {ch(0).key: (9, false, true), ch(1).key: (3, false, true), ch(2).key: (9, true, false)});
    expect(h.latest, isEmpty, reason: 'hidden and marked stay off the list');
  });

  test('clearing while a series is being read brings nothing of it back', () async {
    final h = await history();
    h.record(ch(0), 4);
    await h.flush();
    await h.reload();
    final coming = h.loadSeries(s.seriesKey);
    await Future<void>.delayed(Duration.zero);
    h.clear();
    await coming;
    expect(h.latest, isEmpty);
    expect(h.anyIn(s.seriesKey), isFalse);
  });

  test('how far down a page reading was left survives a restart, and goes with the page', () async {
    var h = await history();
    h
      ..record(ch(0), 2, within: .625)
      ..record(ch(1), 3, within: .5)
      ..record(ch(1), 4)
      ..record(ch(2), 1, within: .25)
      ..markRead([ch(2)]);
    await h.flush();
    await closeAll();
    h = await history();
    final all = await h.everything();
    expect([for (var i = 0; i < 3; i++) all[ch(i).key]!.spot], [(page: 2, within: .625), (page: 4, within: null), (page: 9, within: null)]);
    await h.hide(s.seriesKey);
    await h.flush();
    expect((await h.everything())[ch(0).key]!.within, .625, reason: 'hidden from the list, still there');
  });

  test('a hon.db made before places on a page were kept opens with its readings, and keeps them from then on', () async {
    sqlite3.open(path('hon.db'))
      ..execute('CREATE TABLE series (key TEXT PRIMARY KEY, details TEXT NOT NULL) WITHOUT ROWID')
      ..execute('''CREATE TABLE history (
        series TEXT NOT NULL, chapter TEXT NOT NULL, page INTEGER NOT NULL, at INTEGER NOT NULL,
        pages INTEGER NOT NULL DEFAULT 0, title TEXT NOT NULL DEFAULT '', number REAL, posted TEXT, gallery TEXT,
        marked INTEGER NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0, read INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (series, chapter)) WITHOUT ROWID''')
      ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID')
      ..execute("CREATE TABLE summary (series TEXT PRIMARY KEY, unread INTEGER, stale INTEGER NOT NULL DEFAULT 1) WITHOUT ROWID")
      ..execute("INSERT INTO history (series, chapter, page, at, pages) VALUES ('site:s', 'c1', 6, 1000000, 10)")
      ..execute('PRAGMA user_version = 2')
      ..close();
    var h = await history();
    expect((await h.everything())[ch(0).key]!.spot, (page: 6, within: null));
    h.record(ch(1), 3, within: .5);
    await h.flush();
    await closeAll();
    h = await history();
    expect({for (final e in (await h.everything()).values) e.key: e.spot},
        {ch(0).key: (page: 6, within: null), ch(1).key: (page: 3, within: .5)});
  });

  test('a hon.db made before titles kept how far they are read opens with its titles, counted again', () async {
    final raw = sqlite3.open(path('hon.db'));
    for (final sql in honSchema.create.where((s) => !s.startsWith('ALTER TABLE summary') && !s.contains('linked_'))) {
      raw.execute(sql);
    }
    raw
      ..execute("INSERT INTO history (series, chapter, page, at, pages) VALUES ('site:s', 'c1', 6, 1000000, 10)")
      ..execute("INSERT INTO summary (series, unread, chapters, inputs, stale) VALUES ('site:s', 3, 4, 'then', 0)")
      ..execute('PRAGMA user_version = 3')
      ..close();
    final h = await history();
    expect((await h.everything())[ch(0).key]!.page, 6);
    await closeAll();
    final after = sqlite3.open(path('hon.db'));
    addTearDown(after.close);
    expect(after.select('PRAGMA user_version').single.values.single, 5);
    expect(after.select('SELECT * FROM linked_titles'), isEmpty);
    final row = after.select('SELECT unread, done, total FROM summary').single;
    expect(row.values, [3, 0, 0]);
  });

  test('a history.json an older Hon wrote after the move comes in again, and what was read later wins', () async {
    final t0 = DateTime(2026, 1, 1, 10), later = DateTime.now().add(const Duration(hours: 1));
    Map<String, Object?> e(Gallery g, int page, DateTime at) => {'gallery': g.toJson(), 'page': page, 'at': at.toIso8601String()};
    File(path('history.json')).writeAsStringSync(jsonEncode([e(ch(0), 3, t0)]));
    var h = await history();
    h.record(ch(0), 5);
    await h.flush();
    await closeAll();

    // The older Hon read on from its own copy: chapter 1 at an older position, chapter 2 later.
    File(path('history.json')).writeAsStringSync(jsonEncode([e(ch(0), 1, t0.add(const Duration(minutes: 1))), e(ch(1), 7, later)]));
    h = await history();
    expect((await h.everything())[ch(0).key]!.page, 5, reason: 'read later here');
    expect((await h.everything())[ch(1).key]!.page, 7, reason: 'read later there');
  });

  test('a damaged hon.db comes back from its .bak, and the damaged file is kept', () async {
    var h = await history();
    h.record(ch(0), 2);
    await h.db.flush();
    await h.db.backupNow();
    h.record(ch(1), 6);
    await closeAll();
    File(path('hon.db')).writeAsBytesSync(utf8.encode('this is not a database ' * 200));

    h = await history();
    expect((await h.everything()).keys, [ch(0).key], reason: 'as the copy has it');
    final r = h.db.recovered!;
    expect(r.copyFrom, isNotNull);
    expect(File(r.keptAs).readAsStringSync(), startsWith('this is not a database'));
  });

  test('a damaged hon.db without a .bak starts again from history.json', () async {
    File(path('history.json')).writeAsStringSync(jsonEncode([
      {'gallery': ch(1).toJson(), 'page': 4, 'at': '2026-12-01T10:00:00.000'},
    ]));
    var h = await history();
    h.record(ch(0), 2);
    await closeAll();
    File(path('hon.db')).writeAsBytesSync(utf8.encode('this is not a database ' * 200));

    h = await history();
    expect(h.db.recovered!.copyFrom, isNull);
    expect((await h.everything()).keys, [ch(1).key]);
  });

  test('a hon.db that can\'t be opened is left as it is and never written', () async {
    var h = await history();
    h.record(ch(0), 2);
    await closeAll();
    final before = File(path('hon.db')).readAsBytesSync();
    await Process.run('chmod', ['000', path('hon.db')]);
    addTearDown(() => Process.runSync('chmod', ['600', path('hon.db')]));

    h = await history();
    expect(h.db.unreadable, isNotNull);
    h.record(ch(1), 3);
    await h.db.flush();
    expect(h.db.unsaved, isTrue);
    Process.runSync('chmod', ['600', path('hon.db')]);
    expect(File(path('hon.db')).readAsBytesSync(), before);
  }, skip: Platform.isWindows ? 'chmod' : null);

  test('a hon.db from a newer Hon is read, and not written', () async {
    var h = await history();
    h.record(ch(0), 2);
    await closeAll();
    final raw = sqlite3.open(path('hon.db'))..execute('PRAGMA user_version = 99');
    raw.close();

    h = await history();
    expect((await h.everything())[ch(0).key]!.page, 2);
    expect(h.db.unreadable, contains('newer'));
    h.record(ch(0), 8);
    await h.db.flush();
    await closeAll();
    final check = sqlite3.open(path('hon.db'), mode: OpenMode.readOnly);
    addTearDown(check.close);
    expect(check.select('SELECT page FROM history').single['page'], 2);
    expect(check.select('PRAGMA user_version').single.values.single, 99);
  });

  test('a write that fails stays, says why, and goes in when tried again', () async {
    final h = await history();
    final other = sqlite3.open(path('hon.db'))..execute('BEGIN EXCLUSIVE');
    h.record(ch(0), 2);
    await expectLater(h.db.flush(), throwsA(anything));
    expect(h.db.error, isNotNull);
    expect(h.db.unsaved, isTrue);

    other
      ..execute('COMMIT')
      ..close();
    for (var i = 0; i < 100 && h.db.error != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(h.db.error, isNull, reason: 'tried again by itself');
    expect(h.db.unsaved, isFalse);
    final check = sqlite3.open(path('hon.db'), mode: OpenMode.readOnly);
    addTearDown(check.close);
    expect(check.select('SELECT page FROM history').single['page'], 2);
  });

  test('reading done while history.json was brought in is still there when Hon reads hon.db after it', () async {
    File('test/fixtures/history_hard.json').copySync(path('history.json'));
    final db = await Db.open(path('hon.db'), honSchema);
    opened.add(db);
    final h = History(db, Settings(), json: path('history.json'));
    await h.bringIn();
    h.record(ch(0), 4);
    await h.reload();
    expect((await h.everything())[ch(0).key]?.page, 4);
    expect((await h.everything())['s:dup#1a']?.page, 19);
  });

  test('closing hon.db again returns, and a read after it fails instead of waiting', () async {
    final db = await Db.open(path('hon.db'), honSchema);
    await db.close();
    await db.close().timeout(const Duration(seconds: 5));
    await expectLater(db.read(readMeta, 'library').timeout(const Duration(seconds: 5)), throwsStateError);
  });

  test('after a restart History knows each series\' last reading, and reads a series\' chapters only when asked', () async {
    final other = Gallery(source: 'site', id: 'o', title: 'Other', kind: 'series', chapters: [const Chapter(id: 'x', title: 'X', pages: 4)]);
    final one = Gallery(source: 'site', id: 'one', title: 'One shot', pages: 6);
    var h = await history();
    h.record(ch(0), 9);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    h.record(other.chapterOf(other.chapters.first), 1);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    h.record(one, 2);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    h.markRead([ch(2)]);
    await h.flush();
    await closeAll();

    h = await history();
    expect([for (final p in h.latest) p.key], [one.key, other.chapterOf(other.chapters.first).key, ch(0).key], reason: 'a mark is not a reading');
    expect(h.anyIn(s.seriesKey) && h.anyIn(other.seriesKey) && !h.anyIn('site:never'), isTrue);
    expect(h.lastReadIn(s.seriesKey), h.latest.last.at);
    expect(h.of(one)?.page, 2, reason: 'a gallery without chapters is known at once');

    expect(h.knows(s.seriesKey), isFalse);
    final told = h.versionOf(s.seriesKey);
    expect(h.of(ch(0)), isNull, reason: 'its chapters are still in hon.db');
    expect(h.finished(ch(2)), isFalse);
    await h.loadSeries(s.seriesKey);
    expect(h.versionOf(s.seriesKey), isNot(told), reason: 'who asked hears they are in');
    expect((h.of(ch(0))?.page, h.finished(ch(2)), h.of(ch(1))), (9, true, null));
    expect(h.knows('site:never') && h.of(Gallery(source: 'site', id: 'never', title: 'N')) == null, isTrue, reason: 'nothing to wait for');
  });

  test('a change to a series still on its way is made once it is in, and saved', () async {
    var h = await history();
    h.record(ch(0), 9);
    await h.flush();
    await closeAll();

    h = await history();
    h
      ..record(ch(1), 3)
      ..markRead([ch(0)])
      ..markUnread([ch(0)]);
    expect(h.knows(s.seriesKey), isFalse);
    await h.flush();
    expect((h.of(ch(1))?.page, h.of(ch(0))), (3, null));
    await closeAll();
    h = await history();
    expect({for (final e in (await h.everything()).values) e.key: e.page}, {ch(1).key: 3});
  });

  test('only the series used lately keep their readings in memory; one not saved yet stays', () async {
    Gallery chapterOf(int i) {
      final g = Gallery(source: 'site', id: 'g$i', title: 'G$i', kind: 'series', chapters: [const Chapter(id: 'c', title: 'C', pages: 4)]);
      return g.chapterOf(g.chapters.first);
    }

    var h = await history();
    for (var i = 0; i < 100; i++) {
      h.record(chapterOf(i), 1);
    }
    await h.flush();
    await closeAll();

    h = await history();
    h.record(chapterOf(0), 2);
    await h.flush();
    h.record(chapterOf(1), 2);
    for (var i = 2; i < 100; i++) {
      await h.loadSeries(chapterOf(i).seriesKey);
    }
    expect([for (var i = 0; i < 100; i++) if (h.knows(chapterOf(i).seriesKey)) i].length, lessThan(100), reason: 'some were let go');
    expect(h.knows(chapterOf(0).seriesKey), isFalse, reason: 'used longest ago, and saved');
    expect(h.knows(chapterOf(1).seriesKey), isTrue, reason: 'its reading isn\'t saved yet');
    expect(h.knows(chapterOf(99).seriesKey), isTrue);
    await h.loadSeries(chapterOf(0).seriesKey);
    expect(h.of(chapterOf(0))?.page, 2, reason: 'read again from hon.db');
  });
}
