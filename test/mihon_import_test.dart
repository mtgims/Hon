import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/migrate.dart';
import 'package:hon/core/mihon_backup.dart';
import 'package:hon/core/mihon_import.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'support/mihon_file.dart';

const _nov = 1762000000000, _dec = 1764600000000;

void main() {
  group('the file', () {
    MihonTitle one(Uint8List f) => MihonBackup.read(f).titles.single;

    test('a title has its details, categories and chapters in reading order', () {
      final b = MihonBackup.read(mihonFile([
        mihonTitle('Solo', author: 'Chugong, Dubu', genres: ['Action'], categories: [0, 1], chapters: [mihonCh(0), mihonCh(1), mihonCh(10.1)]),
      ], categories: ['Reading', 'Later']));
      final t = b.titles.single, g = t.gallery;
      expect((g.source, g.id, g.title, g.thumb), ('mihon/7', '/title/Solo', 'Solo', 'https://img.example/Solo.jpg'));
      expect(g.tags.map((t) => t.key), ['author:Chugong', 'author:Dubu', 'genre:Action', 'status:ongoing']);
      expect(t.categories, ['Reading', 'Later']);
      expect(t.added, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect([for (final c in g.chapters) c.number], [0, 1, 10.1], reason: 'Mihon leaves the 0 out and keeps 10.1 as 10.1000003');
      expect(g.chapters.first.language, 'en');
      expect(g.chapters.first.groups, ['Some Scans']);
      expect(b.sources, {'mihon/7': 'Seven Scans'});
    });

    test('a chapter Mihon found no number in has none', () {
      expect(one(mihonFile([mihonTitle('A', chapters: [mihonCh(-1, url: '/x')])])).gallery.chapters.single.number, isNull);
    });

    test('one that isn\'t zipped reads too', () => expect(one(mihonFile([mihonTitle('A')], zipped: false)).gallery.title, 'A'));

    test('cut anywhere, it is refused whole', () {
      final f = mihonFile([for (var i = 0; i < 30; i++) mihonTitle('T$i', chapters: [mihonCh(1, read: true), mihonCh(2)])]);
      for (var n = 0; n < f.length; n += 7) {
        expect(() => MihonBackup.read(Uint8List.sublistView(f, 0, n)), throwsFormatException, reason: '$n of ${f.length} bytes');
      }
      expect(() => MihonBackup.read(Uint8List.sublistView(f, 0, f.length - 1)), throwsFormatException);
    });

    test('with a byte changed, it is refused', () {
      final f = mihonFile([for (var i = 0; i < 30; i++) mihonTitle('T$i')]);
      f[f.length ~/ 2] ^= 0xff;
      expect(() => MihonBackup.read(f), throwsFormatException);
    });

    test('other files are refused', () {
      for (final f in [utf8.encode('{"version":2}'), utf8.encode('hello there, not a backup'), Uint8List(0), Uint8List(100), gzip.encode(utf8.encode('zipped text'))]) {
        expect(() => MihonBackup.read(Uint8List.fromList(f)), throwsFormatException);
      }
    });

    test('one that unpacks to too much is refused before it fills the memory', () {
      final bomb = Uint8List.fromList(gzip.encode(Uint8List(8 << 20)));
      expect(() => MihonBackup.read(bomb, maxUnpacked: 1 << 20), throwsFormatException);
    });
  });

  group('bringing it in', () {
    late Directory dir;
    late Db db;
    late Settings settings;
    late Shelf shelf;
    late History history;
    late MihonImport into;
    late Map<String, String> names;
    var ahead = Duration.zero;

    Future<void> start() async {
      db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
      settings = Settings();
      shelf = Shelf(db: db);
      history = History(db, settings);
      await history.load();
      await shelf.load();
      names = {};
      into = MihonImport(shelf, history, settings, nameSources: names.addAll, clock: () => DateTime.now().add(ahead));
    }

    Future<void> restart() async {
      await db.close();
      await start();
    }

    /// Everything the user has, as the file on disk has it.
    Future<String> all() async {
      await db.flush();
      return db.read(_dump, null);
    }

    Future<MihonResult> bring(Uint8List f) async => into.bringIn(await MihonImport.look(f));

    setUp(() async {
      ahead = Duration.zero;
      dir = Directory.systemTemp.createTempSync('hon-mihon');
      await start();
    });
    tearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });

    final file = mihonFile([
      mihonTitle('Solo', categories: [0], chapters: [mihonCh(1, read: true, at: _nov), mihonCh(2, page: 4, at: _dec), mihonCh(3)]),
      mihonTitle('Tower', categories: [1], chapters: [mihonCh(1, read: true), mihonCh(2, page: 6), mihonCh(3)]),
      mihonTitle('Only read', favorite: false, chapters: [mihonCh(1, read: true)]),
    ], categories: ['Reading', 'Later']);
    const solo = 'mihon/7:/title/Solo', tower = 'mihon/7:/title/Tower';

    test('says what a file holds before anything goes in', () async {
      final before = await all(), l = await MihonImport.look(file);
      expect((l.titles, l.onlyRead, l.read), (2, 1, 3));
      expect(l.categories, ['Reading', 'Later']);
      expect(l.sources, [(id: 'mihon/7', name: 'Seven Scans', titles: 2)]);
      expect(await all(), before);
    });

    test('titles, categories and progress are there at once, and after a restart', () async {
      shelf.addCategory('reading');
      expect(await bring(file), (added: 2, there: 0, readings: 5));
      expect(names, {'mihon/7': 'Seven Scans'});
      Future<void> check() async {
        expect(shelf.entries.keys, [solo, tower]);
        expect([for (final c in shelf.categories) c.name], ['reading', 'Later'], reason: 'a category of that name is used, not made again');
        expect(shelf[solo]!.categories, [shelf.categories.first.id]);
        expect([for (final c in await shelf.chaptersOf(solo)) c.number], [1, 2, 3]);
        final h = await history.everything();
        expect((h['$solo#/ch/1.0']!.read, h['$solo#/ch/1.0']!.at), (true, DateTime.fromMillisecondsSinceEpoch(_nov)));
        expect((h['$solo#/ch/2.0']!.page, h['$solo#/ch/2.0']!.read), (4, false));
        expect((h['$tower#/ch/1.0']!.marked, h['$tower#/ch/2.0']!.page), (true, 6));
        expect([for (final e in history.latest) e.seriesKey], [solo], reason: 'History lists no reading without a date');
        expect(h['mihon/7:/title/Only read#/ch/1.0']!.marked, isTrue, reason: 'not in the library there: its progress comes, not the title');
      }

      await check();
      await restart();
      await check();
    });

    test('the same file again changes nothing, and Undo still takes back the first', () async {
      final before = await all();
      await bring(file);
      final once = await all();
      expect(await bring(file), (added: 0, there: 2, readings: 0));
      expect(await all(), once);
      expect((await into.last())!.titles, 2);
      expect(await into.undo(), 2);
      expect(await all(), before);
    });

    test('a newer backup adds its chapters and progress, and keeps what was done in Hon', () async {
      await bring(file);
      final list = await shelf.chaptersOf(solo), g = Gallery.fromJson(shelf[solo]!.gallery.toJson())..chapters = list;
      final mine = shelf.addCategory('Mine');
      shelf.setCategories([solo], [mine.id]);
      history.record(g.chapterOf(list[1]), 9);
      await bring(mihonFile([
        mihonTitle('Solo', categories: [0], chapters: [mihonCh(1, page: 2, at: _dec), mihonCh(2, read: true, at: _nov), mihonCh(4)]),
      ], categories: ['Reading']));
      expect([for (final c in await shelf.chaptersOf(solo)) c.number], [1, 2, 3, 4]);
      expect(shelf[solo]!.categories, [mine.id]);
      final h = await history.everything();
      expect((h['$solo#/ch/1.0']!.page, h['$solo#/ch/1.0']!.read), (2, true), reason: 'opened again there: still read');
      expect((h['$solo#/ch/2.0']!.page, h['$solo#/ch/2.0']!.read), (9, true), reason: 'left later here, and read there');
    });

    test('a failure halfway leaves everything as it was', () async {
      await bring(mihonFile([mihonTitle('Before', chapters: [mihonCh(1, read: true, at: _nov)])]));
      await db.close();
      sqlite3.open(p.join(dir.path, 'hon.db'))
        ..execute("CREATE TRIGGER full BEFORE INSERT ON history WHEN NEW.series = '$tower' BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        ..close();
      await start();
      final before = await all();
      await expectLater(bring(file), throwsStateError);
      expect(await all(), before);
      expect(shelf.entries.keys, ['mihon/7:/title/Before']);
      expect(shelf.categories, isEmpty);
      await restart();
      expect(await all(), before);
    });

    test('the copy of hon.db made first has everything from before it', () async {
      final own = Gallery(source: 'site', id: 'own', title: 'Mine', kind: 'series');
      shelf.add(own);
      await bring(file);
      final bak = sqlite3.open(p.join(dir.path, 'hon.db.bak'));
      addTearDown(bak.close);
      expect([for (final r in bak.select('SELECT key FROM titles')) r['key']], ['site:own']);
    });

    test('Undo works after a restart, and puts back exactly what was there', () async {
      final own = Gallery(source: 'site', id: 'own', title: 'Mine', kind: 'series', chapters: [const Chapter(id: 'c1', title: '', number: 1)]);
      shelf.add(own);
      history.record(own.chapterOf(own.chapters.single), 3);
      final before = await all();
      await bring(file);
      await restart();
      expect((await into.last())!.titles, 2);
      expect(await into.undo(), 2);
      expect(await all(), before);
      expect(await into.last(), isNull);
      await restart();
      expect(shelf.entries.keys, ['site:own']);
    });

    test('Undo leaves a title marked since, with all its progress', () async {
      await bring(file);
      final list = await shelf.chaptersOf(tower), g = Gallery.fromJson(shelf[tower]!.gallery.toJson())..chapters = list;
      await history.loadSeries(tower);
      history.markRead([g.chapterOf(list[1])]);
      expect(await into.undo(), 1);
      expect(shelf.entries.keys, [tower]);
      expect([for (final c in shelf.categories) c.name], ['Later'], reason: 'its category is still used');
      final h = await history.everything();
      expect(h.keys, ['$tower#/ch/1.0', '$tower#/ch/2.0']);
      expect(h.values.every((x) => x.marked), isTrue);
    });

    test('a title moved to a source stays there: it isn\'t added again, gets later progress, and Undo leaves it', () async {
      await bring(file);
      final to = Gallery(source: 'site', id: 'solo', title: 'Solo', kind: 'series', chapters: [for (var i = 1; i <= 4; i++) Chapter(id: 'c$i', title: '', number: i.toDouble())]);
      await migrate([(from: shelf[solo]!.gallery, to: to, filesKept: false, language: '')], history: history, shelf: shelf, settings: settings);
      await restart();
      final r = await bring(mihonFile([
        mihonTitle('Solo', chapters: [mihonCh(1, read: true, at: _nov), mihonCh(2, page: 4, at: _dec), mihonCh(3, read: true, at: _dec + 1000)]),
      ]));
      expect((r.added, r.there), (0, 1));
      expect(shelf.entries.keys, unorderedEquals([to.seriesKey, tower]));
      var h = await history.everything();
      expect((h['site:solo#c1']!.read, h['site:solo#c2']!.page, h['site:solo#c3']!.read), (true, 4, true));

      await into.undo();
      expect((await history.everything()).containsKey('site:solo#c3'), isFalse);
      expect(await into.undo(), 1, reason: 'the first import: the title not moved');
      h = await history.everything();
      expect(shelf.entries.keys, [to.seriesKey]);
      expect((h['site:solo#c1']!.read, h['site:solo#c2']!.page), (true, 4));
      expect(h.containsKey('$solo#/ch/1.0'), isTrue, reason: 'the move can still be undone with its progress');
    });

    test('what was read of a title not in Mihon\'s library is in History, and Undo takes it back', () async {
      final before = await all();
      await bring(mihonFile([mihonTitle('Gone', favorite: false, chapters: [mihonCh(1, read: true, at: _nov)])]));
      expect(shelf.entries, isEmpty);
      final (l, _) = await history.latestEntries();
      expect((l.single.gallery.title, l.single.gallery.chapterNumber, l.single.at), ('Gone', 1, DateTime.fromMillisecondsSinceEpoch(_nov)));
      await into.undo();
      expect(await all(), before);
    });

    test('clearing the history clears what the import notes of it, and Undo still takes the titles back', () async {
      await bring(file);
      history.clear();
      await db.flush();
      final notes = await db.read(_notes, null);
      expect(notes, isNot(contains('/ch/')));
      expect(await into.undo(), 2);
      expect(shelf.entries, isEmpty);
    });

    Future<int> back() async => into.bringBack((await into.undone()).first);

    test('an import can be undone for 7 days, and not after', () async {
      await bring(file);
      ahead = const Duration(days: 6, hours: 23);
      expect(await into.wouldUndo(), (go: 2, stay: 0));
      ahead = const Duration(days: 7, minutes: 1);
      final before = await all();
      expect((await into.last(), await into.wouldUndo()), (null, null));
      expect(await into.undo(), 0);
      expect(await all(), before);
      expect(shelf.entries, hasLength(2));
    });

    test('an undone import comes back as it was, also after a restart, and can be undone again', () async {
      shelf.addCategory('Mine');
      await bring(file);
      final before = await all();
      expect(await into.undo(), 2);
      await restart();
      expect(shelf.entries, isEmpty);
      final u = (await into.undone()).single;
      expect(u.titles, 2);
      expect(await into.bringBack(u), 2);
      expect(await all(), before);
      expect(await into.undone(), isEmpty);
      await restart();
      expect([for (final c in shelf.categories) c.name], ['Mine', 'Reading', 'Later']);
      expect([for (final c in shelf[solo]!.categories) shelf.category(c)!.name], ['Reading']);
      expect(await into.undo(), 2);
    });

    test('it comes back on the source its titles had moved to', () async {
      await bring(file);
      final to = Gallery(source: 'site', id: 'solo', title: 'Solo', kind: 'series', chapters: [for (var i = 1; i <= 4; i++) Chapter(id: 'c$i', title: '', number: i.toDouble())]);
      await into.followed(await migrate([(from: shelf[solo]!.gallery, to: to, filesKept: false, language: '')], history: history, shelf: shelf, settings: settings));
      final before = await all();
      expect(await into.undo(), 2);
      expect(shelf.entries, isEmpty);
      expect(await back(), 2);
      expect(await all(), before);
      expect(shelf.whereNow(solo), to.seriesKey);
    });

    test('says how many stay, and bringing the rest back leaves what was read since', () async {
      await bring(file);
      final list = await shelf.chaptersOf(tower), g = Gallery.fromJson(shelf[tower]!.gallery.toJson())..chapters = list;
      await history.loadSeries(tower);
      history.record(g.chapterOf(list[1]), 11);
      expect(await into.wouldUndo(), (go: 1, stay: 1));
      expect(await into.undo(), 1);
      history.record(g.chapterOf(list[2]), 2);
      expect(await back(), 1);
      expect(shelf.entries.keys, unorderedEquals([solo, tower]));
      final h = await history.everything();
      expect((h['$tower#/ch/2.0']!.page, h['$tower#/ch/3.0']!.page, h['$solo#/ch/1.0']!.read), (11, 2, true));
    });

    test('the backup brought in again since is not doubled, and what was read in between wins', () async {
      await bring(file);
      await into.undo();
      await bring(file);
      final list = await shelf.chaptersOf(solo), g = Gallery.fromJson(shelf[solo]!.gallery.toJson())..chapters = list;
      await history.loadSeries(solo);
      history.record(g.chapterOf(list[1]), 9);
      final mine = shelf.addCategory('Mine');
      shelf.setCategories([solo], [mine.id]);
      expect(await back(), 0);
      expect(shelf.entries.keys, [solo, tower]);
      expect(shelf[solo]!.categories, [mine.id]);
      expect([for (final c in shelf.categories) c.name], ['Reading', 'Later', 'Mine']);
      expect((await history.everything())['$solo#/ch/2.0']!.page, 9);
    });

    test('a failure while bringing it back leaves it there to try again', () async {
      await bring(file);
      await into.undo();
      final before = await all();
      await db.close();
      sqlite3.open(p.join(dir.path, 'hon.db'))
        ..execute("CREATE TRIGGER full BEFORE INSERT ON history WHEN NEW.series = '$tower' BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        ..close();
      await start();
      await expectLater(back(), throwsStateError);
      expect(await all(), before);
      expect((shelf.entries.length, shelf.categories.length), (0, 0));
      await db.close();
      sqlite3.open(p.join(dir.path, 'hon.db'))
        ..execute('DROP TRIGGER full')
        ..close();
      await start();
      expect(await back(), 2);
    });

    test('a failure while undoing keeps the import, and nothing to bring back', () async {
      await bring(file);
      await db.close();
      sqlite3.open(p.join(dir.path, 'hon.db'))
        ..execute("CREATE TRIGGER full BEFORE INSERT ON meta WHEN NEW.key LIKE '$undoneRecord%' BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        ..close();
      await start();
      final before = await all();
      await expectLater(into.undo(), throwsStateError);
      expect(await all(), before);
      expect(shelf.entries, hasLength(2));
      expect(await into.undone(), isEmpty);
    });

    test('clearing the history clears what was read in an undone import; its titles still come back', () async {
      await bring(file);
      await into.undo();
      history.clear();
      await db.flush();
      expect(await back(), 2);
      expect(await history.everything(), isEmpty);
    });

    test('of undone imports the last 5 are kept', () async {
      for (var i = 0; i < 7; i++) {
        await bring(mihonFile([mihonTitle('T$i')]));
        await into.undo();
      }
      expect(await into.undone(), hasLength(5));
      await back();
      expect(shelf.entries.keys, ['mihon/7:/title/T6']);
    });

    test('a chapter read there is at its end, also in a copy with other pages', () async {
      await bring(mihonFile([mihonTitle('Done', url: '/done', chapters: [mihonCh(1, read: true, at: _nov), mihonCh(2, read: true, page: 7, at: _dec), mihonCh(3, page: 4, at: _nov)])]));
      final from = shelf['mihon/7:/done']!.gallery;
      await history.loadSeries(from.seriesKey);
      bool end(Gallery g, String c) => history.atEnd(g.chapterOf(Chapter(id: c, title: '')));
      expect([for (final n in ['1.0', '2.0', '3.0']) end(from, '/ch/$n')], [true, true, false]);
      final to = Gallery(source: 'site', id: 'd', title: 'Done', kind: 'series', chapters: [for (final n in [1.0, 2.0, 3.0]) Chapter(id: 'c$n', title: '', number: n, pages: 20)]);
      await migrate([(from: from, to: to, filesKept: false, language: '')], history: history, shelf: shelf, settings: settings);
      await history.loadSeries(to.seriesKey);
      expect([for (final n in ['1.0', '2.0', '3.0']) end(to, 'c$n')], [true, true, false]);
    });

    test('with history off, titles come in and what was read doesn\'t', () async {
      settings.set('priv.history', false);
      expect((await bring(file)).readings, 0);
      expect(shelf.entries, hasLength(2));
      expect(await history.everything(), isEmpty);
    });

    test('a hon.db that can\'t be written takes nothing in, and its copy is left alone', () async {
      await db.backupNow();
      final bak = File(p.join(dir.path, 'hon.db.bak')).readAsBytesSync();
      await db.close();
      sqlite3.open(p.join(dir.path, 'hon.db'))
        ..execute('PRAGMA user_version = 99')
        ..close();
      await start();
      await expectLater(bring(file), throwsStateError);
      expect(shelf.entries, isEmpty);
      expect(File(p.join(dir.path, 'hon.db.bak')).readAsBytesSync(), bak);
    });
  });

  test('a moved chapter already read there stays read when it was opened again here', () async {
    final h = History.memory(Settings());
    Gallery s(String source) => Gallery(source: source, id: 's', title: 'S', kind: 'series', chapters: [const Chapter(id: 'c1', title: '', number: 1, pages: 10)]);
    final from = s('a'), to = s('b');
    h.record(to.chapterOf(to.chapters.single), 9);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    h.record(from.chapterOf(from.chapters.single), 3);
    await h.copyReadings([(from: from, to: to, filter: const ChapterFilter())]);
    final r = (await h.everything())['b:s#c1']!;
    expect((r.page, r.read), (3, true));
  });
}

String _notes(Database db, Object? _) => db.select("SELECT group_concat(value) FROM meta WHERE key LIKE 'mihon.import/%'").first.columnAt(0) as String;

String _dump(Database db, Object? _) => jsonEncode({
      for (final (t, order) in [('titles', 'key'), ('chapters', 'series, pos'), ('history', 'series, chapter'), ('series', 'key'), ('updates', 'rowid')])
        t: [for (final r in db.select('SELECT * FROM $t ORDER BY $order')) r.values],
      'meta': [for (final r in db.select('SELECT * FROM meta ORDER BY key')) if (!(r['key'] as String).startsWith(undoneRecord) && (r['key'] != 'library' || (jsonDecode(r['value'] as String)['categories'] as List).isNotEmpty)) r.values],
    });
