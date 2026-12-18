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
    expect(h.entries.keys.toSet(), want.keys.toSet());
    for (final e in want.values) {
      final got = h.entries[e.gallery.key]!;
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
    final hidden = h.hide(s.seriesKey);
    expect(hidden, isNotEmpty);
    await closeAll();
    h = await history();
    expect({for (final e in h.entries.values) e.key: (e.page, e.marked, e.hidden)},
        {ch(0).key: (9, false, true), ch(1).key: (3, false, true), ch(2).key: (9, true, false)});
    expect(h.latest, isEmpty, reason: 'hidden and marked stay off the list');
  });

  test('a history.json an older Hon wrote after the move comes in again, and what was read later wins', () async {
    final t0 = DateTime(2026, 1, 1, 10), later = DateTime.now().add(const Duration(hours: 1));
    Map<String, Object?> e(Gallery g, int page, DateTime at) => {'gallery': g.toJson(), 'page': page, 'at': at.toIso8601String()};
    File(path('history.json')).writeAsStringSync(jsonEncode([e(ch(0), 3, t0)]));
    var h = await history();
    h.record(ch(0), 5);
    await closeAll();

    // The older Hon read on from its own copy: chapter 1 at an older position, chapter 2 later.
    File(path('history.json')).writeAsStringSync(jsonEncode([e(ch(0), 1, t0.add(const Duration(minutes: 1))), e(ch(1), 7, later)]));
    h = await history();
    expect(h.entries[ch(0).key]!.page, 5, reason: 'read later here');
    expect(h.entries[ch(1).key]!.page, 7, reason: 'read later there');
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
    expect(h.entries.keys, [ch(0).key], reason: 'as the copy has it');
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
    expect(h.entries.keys, [ch(1).key]);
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
    expect(h.entries[ch(0).key]!.page, 2);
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
    await Future<void>.delayed(const Duration(milliseconds: 200));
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
    expect(h.entries[ch(0).key]?.page, 4);
    expect(h.entries['s:dup#1a']?.page, 19);
  });

  test('closing hon.db again returns, and a read after it fails instead of waiting', () async {
    final db = await Db.open(path('hon.db'), honSchema);
    await db.close();
    await db.close().timeout(const Duration(seconds: 5));
    await expectLater(db.read(readMeta, 'library').timeout(const Duration(seconds: 5)), throwsStateError);
  });
}
