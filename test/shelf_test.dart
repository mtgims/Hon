import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/background.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:path/path.dart' as p;

Gallery series(String id, {List<String> chapters = const []}) => Gallery(
    source: 'site',
    id: id,
    title: 'Series $id',
    kind: 'series',
    chapters: [for (final (i, c) in chapters.indexed) Chapter(id: c, title: '', number: i + 1.0, pages: 10)]);

Gallery single(String id) => Gallery(source: 'site', id: id, title: 'Gallery $id', pages: 5);

/// Favorites in pages of two, newest first: f5, f4 | f3, f2 | f1.
class FavSource extends Source {
  List<String> ids = ['f5', 'f4', 'f3', 'f2', 'f1'];
  final asked = <String?>[];
  bool signed = true;
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => signed;
  @override
  bool get hasFavorites => true;
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    asked.add(cursor);
    final at = int.parse(cursor ?? '0');
    final next = at + 2 < ids.length ? '${at + 2}' : null;
    return ResultPage([for (final i in ids.skip(at).take(2)) single(i)], next: next);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Answers detail() with [chapters] for each series id; [onDetail] runs while it "waits".
/// Answers only once [gate] opens.
class GatedSource extends SeriesSource {
  final gate = Completer<void>();
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return super.detail(g);
  }
}

class SeriesSource extends Source {
  final chapters = <String, List<String>>{};
  final asked = <String>[];
  void Function(String id)? onDetail;
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    asked.add(g.id);
    onDetail?.call(g.id);
    if (!chapters.containsKey(g.id)) throw SourceException('gone');
    return series(g.id, chapters: chapters[g.id]!);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Holds its second page until the test lets it answer.
class HeldFavSource extends FavSource {
  final hold = Completer<void>();
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    if (cursor == '2') {
      asked.add(cursor);
      await hold.future;
      asked.removeLast();
    }
    return super.favorites(cursor: cursor, query: query, folder: folder);
  }
}

/// Fails every title with [error], or only those in [broken]; null answers.
class FailingSource extends SeriesSource {
  @override
  final String id;
  Exception? error = SourceException('Connection refused');
  Set<String>? broken;
  FailingSource(this.id);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    asked.add(g.id);
    if (error case final e? when broken?.contains(g.id) ?? true) throw e;
    return Gallery(source: id, id: g.id, title: g.title, kind: 'series');
  }
}

/// A source of its own name whose details take a while; [busy] counts calls in flight.
class SlowSource extends SeriesSource {
  @override
  final String id;
  final void Function(int delta) busy;
  SlowSource(this.id, this.busy);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    onDetail?.call(g.id);
    busy(1);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    busy(-1);
    return Gallery(source: id, id: g.id, title: g.title, kind: 'series');
  }
}

/// Also lists updated titles: [listed] newest first, [perPage] a page.
class UpdatesSource extends SeriesSource {
  List<({String id, DateTime? updated})> listed = [];
  int perPage = 2;
  bool broken = false;
  final pagesRead = <String?>[];
  @override
  Future<bool> get listsUpdates async => true;
  @override
  Future<UpdatedPage> updated(DateTime since, {String? cursor}) async {
    pagesRead.add(cursor);
    if (broken) throw SourceException('down');
    final at = int.parse(cursor ?? '0');
    return (items: listed.skip(at).take(perPage).toList(), next: at + perPage < listed.length ? '${at + perPage}' : null);
  }
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('shelf'));
  tearDown(() async => dir.delete(recursive: true));

  // hon.db in the test's folder, opened again as on a restart.
  Future<Shelf> opened({String? json}) async {
    final db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    addTearDown(db.close);
    return Shelf(db: db, json: json);
  }

  Future<Shelf> restarted() async {
    final s = await opened();
    await s.load();
    return s;
  }

  test('starts empty', () {
    final s = Shelf();
    expect(s.entries, isEmpty);
    expect(s.categories, isEmpty);
  });

  test('keeps titles and categories across a restart', () async {
    final s = await opened();
    await s.load();
    final c = s.addCategory(' Reading ');
    s.add(series('1', chapters: ['a', 'b']), categories: [c.id]);
    s.add(single('2'));
    c.sort = 'title';
    s.categoryChanged(c);
    await s.db.flush();

    final t = await restarted();
    expect(t.categories.single.name, 'Reading');
    expect(t.categories.single.sort, 'title');
    expect(t.entries.keys, ['site:1', 'site:2']);
    expect(t['site:1']!.categories, [c.id]);
    expect(t['site:1']!.gallery.chapters, isEmpty, reason: 'chapter lists stay in hon.db');
    expect((await t.chaptersOf('site:1')).map((c) => c.id), ['a', 'b']);
  });

  test('a library.json that doesn\'t read is set aside when brought in, and its last good copy comes in', () async {
    final path = p.join(dir.path, 'library.json');
    final good = Shelf()..add(single('1'));
    File('$path.bak').writeAsStringSync(jsonEncode(await good.exportJson()));
    await File(path).writeAsString('{not json');
    final s = await opened(json: path);
    await s.load();
    expect(s.entries.keys, ['site:1']);
    final kept = dir.listSync().where((f) => p.basename(f.path).startsWith('library.json.damaged-')).single;
    expect(File(kept.path).readAsStringSync(), '{not json');
  });

  test('a library.json from before comes in whole, and is what hon.db gives back after a restart', () async {
    final path = p.join(dir.path, 'library.json');
    File('test/fixtures/library_before.json').copySync(path);
    final s = await opened(json: path);
    await s.load();
    await s.db.flush();
    final t = await restarted();
    expect(await t.exportJson(), jsonDecode(File('test/fixtures/library_before.json').readAsStringSync()));
  });

  test('a library.json an older Hon wrote after the move comes in again and joins what hon.db has', () async {
    final path = p.join(dir.path, 'library.json');
    final before = File('test/fixtures/library_before.json').readAsStringSync();
    File(path).writeAsStringSync(before);
    final s = await opened(json: path);
    await s.load();
    final mine = s.addCategory('Mine');
    s.add(series('new', chapters: ['n1']), categories: [mine.id]);
    s.setCategories(['s:dup'], [mine.id]);
    await s.db.flush();

    final j = jsonDecode(before) as Map<String, dynamic>;
    final dup = (j['entries'] as List).cast<Map<String, dynamic>>().firstWhere((e) => e['gallery']['id'] == 'dup');
    final third = {'id': '3a', 'title': '', 'number': 3, 'posted': '2025-04-01T00:00:00.000', 'groups': ['A'], 'language': 'en'};
    dup['categories'] = ['c1'];
    (dup['gallery']['chapters'] as List).add(third);
    (j['updates'] as List).insert(0, {'key': 's:dup', 'chapter': third, 'at': '2025-04-01T00:00:00.000'});
    j['lastCheck'] = '2025-04-01T00:00:00.000';
    // The older Hon numbers its categories: the next is c2.
    (j['categories'] as List).add({'id': 'c2', 'name': 'Old'});
    File(path).writeAsStringSync(jsonEncode(j));

    final t = await opened(json: path);
    expect(await t.toBringIn(), isTrue);
    await t.load();
    expect(t.entries.keys, containsAll(['s:dup', 's:lang', 'site:new']));
    expect(t.categories.map((c) => c.name), unorderedEquals(['X', 'Mine', 'Old']));
    expect(t['s:dup']!.categories, unorderedEquals(['c1', mine.id]));
    expect(t['site:new']!.categories, [mine.id]);
    expect((await t.chaptersOf('s:dup')).map((c) => c.id), ['1a', '1b', '2a', '2b', '3a']);
    expect([for (final u in t.updates) u.chapter.id], ['3a', '2b']);
    expect(t.lastCheck, DateTime.parse('2025-04-01T00:00:00.000'));
    await t.db.flush();

    final u = await opened(json: path);
    expect(await u.toBringIn(), isFalse, reason: 'the same library.json came in again');
  });

  test('titles and categories added while library.json was brought in are still there when Hon reads hon.db after it', () async {
    final path = p.join(dir.path, 'library.json');
    File('test/fixtures/library_before.json').copySync(path);
    final s = await opened(json: path);
    await s.bringIn();
    final mine = s.addCategory('Mine');
    s.add(series('new', chapters: ['a']), categories: [mine.id]);
    await s.db.flush();
    await s.reload();
    expect(s.entries.keys, containsAll(['s:dup', 'site:new']));
    expect(s.categories.map((c) => c.name), unorderedEquals(['X', 'Mine']));
    expect((await s.chaptersOf('site:new')).map((c) => c.id), ['a']);
  });

  test('the library\'s header joins what this run changed with what hon.db has, and leaves the rest to it', () {
    final base = {
      'all': {'id': 'all', 'name': 'All'},
      'categories': [
        {'id': 'a', 'name': 'A'},
        {'id': 'b', 'name': 'B'},
      ],
      'leftOut': ['k1'],
      'deleted': ['d1', 'd2'],
    };
    final mine = {
      'all': {'id': 'all', 'name': 'All', 'sort': 'title'},
      'categories': [
        {'id': 'b', 'name': 'B renamed'},
        {'id': 'n', 'name': 'New'},
      ],
      'lastCheck': '2026-01-02T00:00:00.000',
      'leftOut': ['k2'],
      'deleted': ['d2', 'd3'],
    };
    final theirs = {
      'all': {'id': 'all', 'name': 'All'},
      'saved': {'id': 'saved', 'name': 'Saved', 'sort': 'added'},
      'categories': [
        {'id': 'x', 'name': 'X'},
        {'id': 'a', 'name': 'A'},
        {'id': 'b', 'name': 'B'},
      ],
      'lastCheck': '2026-01-01T00:00:00.000',
      'leftOut': ['k1', 'k3'],
      'deleted': ['d1', 'd2', 'd4'],
    };
    expect(mergeHead(base, mine, theirs), {
      'all': {'id': 'all', 'name': 'All', 'sort': 'title'},
      'saved': {'id': 'saved', 'name': 'Saved', 'sort': 'added'},
      'categories': [
        {'id': 'x', 'name': 'X'},
        {'id': 'b', 'name': 'B renamed'},
        {'id': 'n', 'name': 'New'},
      ],
      'lastCheck': '2026-01-02T00:00:00.000',
      'leftOut': unorderedEquals(['k3', 'k2']),
      'deleted': unorderedEquals(['d2', 'd3', 'd4']),
    });
  });

  test('a chapter adds its series, once', () {
    final s = Shelf();
    final x = series('1', chapters: ['a', 'b']);
    s.add(x.chapterOf(x.chapters.first));
    s.add(x);
    expect(s.entries.keys, ['site:1']);
    expect(s['site:1']!.gallery.chapter, isEmpty);
    expect(s.contains(x.chapterOf(x.chapters.last)), isTrue);
  });

  test('refresh updates titles in the library only, and only when something changed', () async {
    final s = Shelf();
    s.add(series('1', chapters: ['a']));
    var calls = 0;
    s.addListener(() => calls++);

    await s.refresh(series('9', chapters: ['a']));
    expect(s.entries.keys, ['site:1']);

    await s.refresh(series('1', chapters: ['a']));
    expect(calls, 0);

    await s.refresh(series('1', chapters: ['a', 'b']));
    expect(calls, 1);
    expect((await s.chaptersOf('site:1')).map((c) => c.id), ['a', 'b']);

    // A card from a search has no chapter list: the known one stays.
    await s.refresh(series('1')..title = 'Renamed');
    expect(s['site:1']!.gallery.title, 'Renamed');
    expect(await s.chaptersOf('site:1'), hasLength(2));
  });

  test('deleting a category keeps its titles; unknown categories are dropped', () {
    final s = Shelf();
    final a = s.addCategory('A'), b = s.addCategory('B');
    s.add(single('1'), categories: [a.id, b.id, 'nope']);
    expect(s['site:1']!.categories, [a.id, b.id]);
    s.deleteCategory(a.id);
    expect(s['site:1']!.categories, [b.id]);
    expect(s.entries, hasLength(1));
    expect(s.addCategory('C').id, isNot(b.id));
  });

  test('removing and restoring', () {
    final s = Shelf();
    s.add(single('1'));
    final e = s.remove('site:1')!;
    expect(s.entries, isEmpty);
    s.restore(e);
    expect(s.contains(single('1')), isTrue);
  });

  test('import replaces the list and refuses other files', () async {
    final s = Shelf();
    s.add(single('1'));
    final other = Shelf()..add(single('2'));
    other.noteDeleted(['fav:1']);
    s.noteDeleted(['fav:2']);
    await s.import(await other.exportJson());
    expect(s.entries.keys, ['site:2']);
    expect(s.deleted, {'fav:1'});
    await expectLater(s.import({'theme.mode': 'dark'}), throwsFormatException);
    await expectLater(s.import({'entries': [{'gallery': 3}, 'x']}), throwsFormatException);
    expect(s.entries.keys, ['site:2']);
  });

  test('a library an import replaced comes back whole, and the one it takes the place of is kept', () async {
    final s = Shelf();
    final cat = s.addCategory('Reading');
    final series = Gallery(source: 'site', id: 's', title: 'S', kind: 'series', chapters: [for (final n in [1.0, 2.0]) Chapter(id: 'c$n', title: '', number: n)]);
    s
      ..add(series, categories: [cat.id])
      ..remove('site:gone', filesKept: true);
    final had = jsonEncode(await s.exportJson());
    await s.import(await (Shelf()..add(single('wrong'))).exportJson());
    expect(s.categories, isEmpty);
    final kept = (await s.earlier()).single;
    expect(kept.titles, 1);

    await s.goBack(kept);
    expect(jsonEncode(await s.exportJson()), had);
    await s.goBack((await s.earlier()).single);
    expect(s.entries.keys, ['site:wrong']);
  });

  test('a wrong library brought in several times never pushes out the one gone back to', () async {
    final s = Shelf()..add(single('mine'));
    for (var i = 0; i < 5; i++) {
      await s.import(await (Shelf()..add(single('wrong$i'))).exportJson());
    }
    final all = await s.earlier();
    expect(all, hasLength(5));
    await s.goBack(all.last);
    expect(s.entries.keys, ['site:mine']);
    expect(await s.earlier(), hasLength(5));
  });

  group('library view', () {
    LibraryItem saved(Gallery g, {List<LibraryItem> chapters = const []}) =>
        LibraryItem(g, p.join(dir.path, g.id), DateTime(2026), chapters: chapters);

    test('the library lists what was added, with its files; Saved lists the disk', () {
      final s = Shelf();
      final both = series('1', chapters: ['a']), keptOnly = single('2'), diskOnly = single('3');
      s.add(both);
      s.add(keptOnly);
      final disk = Library(() => dir.path)
        ..items = [saved(both.series, chapters: [saved(both.chapterOf(both.chapters.first))]), saved(diskOnly)];
      final l = {for (final t in libraryTitles(s, disk)) t.key: t};
      expect(l.keys.toSet(), {'site:1', 'site:2'}, reason: 'a download alone is not in the library');
      expect(l['site:1']!.downloaded && l['site:1']!.entry != null, isTrue);
      expect(l['site:2']!.downloaded, isFalse);
      final onDisk = {for (final t in savedTitles(s, disk)) t.key: t};
      expect(onDisk.keys.toSet(), {'site:1', 'site:3'});
      expect(onDisk['site:1']!.entry, isNotNull);
      expect(onDisk['site:3']!.entry, isNull);
      expect(notInLibrary(s, disk).map((i) => i.gallery.key), ['site:3']);
      expect(libraryCount(s), 2);
    });

    test('unread counts chapters not finished', () {
      final s = Shelf();
      final x = series('1', chapters: ['a', 'b', 'c']);
      s.add(x);
      final read = {'site:1': {'a'}};
      bool Function(String, int)? finished(String series) => switch (read[series]) { final ids? => (id, _) => ids.contains(id), null => null };
      expect(countUnread(x.chapters, const ChapterFilter(), const {}, finished('site:1')), 2);
      expect(countUnread(series('2').chapters, const ChapterFilter(), const {}, finished('site:2')), isNull, reason: 'no chapters known');
    });
  });

  group('favorites import', () {
    test('adds every page to the category; titles already kept join it', () async {
      final s = Shelf(), src = FavSource();
      final c = s.addCategory('Site favs');
      s.add(single('f3'));
      final r = await s.importFavorites(src, c.id);
      expect((r.seen, r.added), (5, 5));
      expect(s.entries, hasLength(5));
      expect(s.entries.values.every((e) => e.categories.contains(c.id)), isTrue);
      expect(src.asked, [null, '2', '4']);
    });

    test('a later pull stops at the first page with nothing new', () async {
      final s = Shelf(), src = FavSource();
      final c = s.addCategory('Site favs');
      await s.importFavorites(src, c.id);
      src
        ..ids = ['f6', ...src.ids]
        ..asked.clear();
      final r = await s.importFavorites(src, c.id, untilKnown: true);
      expect(r.added, 1);
      expect(src.asked, [null, '2']);
    });

    test('stops when cancelled or when the category is deleted meanwhile; removes nothing', () async {
      final s = Shelf(), src = FavSource();
      final c = s.addCategory('Site favs');
      final stop = Stop();
      await s.importFavorites(src, c.id, onProgress: (_, _) => stop.stop(), stop: stop);
      expect(s.entries, hasLength(2));

      s.deleteCategory(c.id);
      final r = await s.importFavorites(src, c.id);
      expect(r.added, 0);
      expect(s.entries, hasLength(2));
    });

    test('a kept import the user stops pulling while its site answers adds no more pages', () async {
      final s = Shelf(), src = HeldFavSource();
      final c = s.addCategory('Site favs')..imports.add(ShelfImport('site', keep: true));
      s.categoryChanged(c);
      final pull = s.pullImports({'site': src});
      await pumpEventQueue();
      expect(src.asked, [null, '2']);
      c.imports.clear();
      s.categoryChanged(c);
      src.hold.complete();
      await pull;
      expect(s.entries, hasLength(2), reason: 'the first page stays');
      expect(src.asked, [null, '2']);
    });

    test('pullImports runs kept imports for signed-in sources only, and they are saved', () async {
      final s = await opened(), src = FavSource();
      await s.load();
      final c = s.addCategory('Site favs')..imports.add(ShelfImport('site', keep: true));
      s.categoryChanged(c);
      src.signed = false;
      await s.pullImports({'site': src});
      expect(s.entries, isEmpty);
      src.signed = true;
      await s.pullImports({'site': src});
      expect(s.entries, hasLength(5));
      await s.db.flush();
      final t = await restarted();
      expect(t.categories.single.imports.single.keep, isTrue);
    });
  });

  group('updates', () {
    test('new chapters are recorded, newest first; a series seen for the first time records none', () async {
      final s = Shelf();
      s.add(series('1'));
      await s.refresh(series('1', chapters: ['a', 'b']));
      expect(s.updates, isEmpty);
      await s.refresh(series('1', chapters: ['a', 'b', 'c', 'd']));
      expect(s.updates.map((u) => u.chapter.id), ['d', 'c']);
      expect(s.unseen, 2);
      s.markSeen();
      expect(s.unseen, 0);
    });

    test('with the list of updates full, a check still says how many it found', () async {
      final s = Shelf(), src = SeriesSource();
      s.add(series('1', chapters: ['a']));
      await s.refresh(series('1', chapters: ['a', for (var i = 0; i < Shelf.maxUpdates; i++) 'n$i']));
      src.chapters['1'] = ['a', for (var i = 0; i < Shelf.maxUpdates; i++) 'n$i', 'last'];
      expect(await s.checkUpdates({'site': src}), 1);
      expect(s.updates, hasLength(Shelf.maxUpdates));
      expect(s.updates.first.chapter.id, 'last');
    });

    test('an update knows the other copies of its chapter that the filter shows, as they come and after a restart', () async {
      Chapter c(String id, double? n, {String l = 'en'}) => Chapter(id: id, title: '', number: n, language: l, pages: 5);
      Gallery of(List<Chapter> l) => series('1')..chapters = l;
      final had = [c('a1', 1), c('a2', 2), c('a3', 3), c('extra', null)];
      List<String> copies(Shelf s, String id) => [for (final x in s.otherCopiesOf(s.updates.firstWhere((u) => u.chapter.id == id))) x.id];
      var s = await opened();
      s.filterOf = (_) => const ChapterFilter(onePerNumber: true, languages: {'en'});
      await s.load();
      s.add(of([had.first]));
      await s.refresh(of(had));
      expect(copies(s, 'a2'), isEmpty);
      await s.refresh(of([...had, c('b1', 1), c('b2', 2), c('s2', 2, l: 'es'), c('s3', 3, l: 'es'), c('extra2', null)]));
      Future<void> check() async {
        expect([for (final id in ['a2', 'a3', 'extra']) copies(s, id)], [['b2'], <String>[], <String>[]]);
        s.filterOf = (_) => const ChapterFilter(onePerNumber: true);
        s.refilter();
        expect(copies(s, 'a2'), ['b2', 's2']);
        s.filterOf = (_) => const ChapterFilter();
        s.refilter();
        expect(copies(s, 'a2'), isEmpty, reason: 'each copy on its own');
      }

      await check();
      await s.db.flush();
      s = await opened();
      s.filterOf = (_) => const ChapterFilter(onePerNumber: true, languages: {'en'});
      await s.load();
      await check();
    });

    test('extra copies recorded before leave the list once, there and in hon.db', () async {
      Chapter c(String id, double n) => Chapter(id: id, title: '', number: n, pages: 5);
      Gallery of(List<Chapter> l) => series('1')..chapters = l;
      var s = await opened();
      await s.load();
      s.add(of([c('a1', 1), c('a2', 2)]));
      await s.refresh(of([c('a1', 1), c('a2', 2), c('b1', 1), c('b2', 2), c('b3', 3)]));
      expect(s.updates, hasLength(3), reason: 'every copy, with nothing chosen');
      await s.db.change((db, _) => db.execute("DELETE FROM meta WHERE key = 'library.updates.withoutExtras'"), null);
      for (var i = 0; i < 2; i++) {
        s = await opened();
        s.filterOf = (_) => const ChapterFilter(onePerNumber: true);
        await s.load();
        await s.db.change((_, _) => null, null);
        expect(s.updates.map((u) => u.chapter.id), ['b3'], reason: 'start ${i + 1}');
      }
    });

    test('a check asks for the series of checked categories only, and records what is new', () async {
      final s = Shelf(), src = SeriesSource();
      final on = s.addCategory('On'), off = s.addCategory('Off')..check = false;
      s.add(series('1', chapters: ['a']), categories: [on.id]);
      s.add(series('2', chapters: ['a']), categories: [off.id]);
      s.add(series('3', chapters: ['a']));
      s.add(single('4'));
      src.chapters.addAll({'1': ['a', 'b'], '2': ['a', 'b'], '3': ['a', 'b', 'c']});
      final fresh = <String>[];
      s.onNewChapters = (e, l) => fresh.addAll(l.map((c) => '${e.key}#${c.id}'));

      expect(await s.checkUpdates({'site': src}), 3);
      expect(src.asked.toSet(), {'1', '3'});
      expect(fresh, ['site:1#b', 'site:3#b', 'site:3#c']);
      expect(s.lastCheck, isNotNull);
      expect(s.checking, isNull);

      s.all.check = false;
      src.asked.clear();
      await s.checkUpdates({'site': src});
      expect(src.asked, ['1']);
    });

    // Every card listens to the shelf: a check of a big library notified it once per title.
    test('a check tells the shelf only what changed, and its progress apart', () async {
      final s = Shelf(), src = SeriesSource();
      for (var i = 0; i < 50; i++) {
        s.add(series('$i', chapters: ['a']));
        src.chapters['$i'] = i == 7 ? ['a', 'b'] : ['a'];
      }
      var told = 0, moved = 0;
      s.addListener(() => told++);
      s.checkProgress.addListener(() => moved++);
      expect(await s.checkUpdates({'site': src}), 1);
      expect(told, lessThanOrEqualTo(2), reason: 'one new chapter, then the end of the check');
      expect(moved, 52);
      expect(s.checking, isNull);
    });

    test('a check asks a few sources at a time, not all of them at once', () async {
      final s = Shelf();
      var now = 0, most = 0;
      final sources = <String, Source>{
        for (var i = 0; i < 6; i++) 's$i': SlowSource('s$i', (d) => most = max(most, now += d)),
      };
      for (var i = 0; i < 6; i++) {
        s.add(Gallery(source: 's$i', id: '1', title: 'Series', kind: 'series'));
      }
      await s.checkUpdates(sources, parallel: 2);
      expect(most, 2);
    });

    test('a series removed while its site answers is left alone; a stop ends the check', () async {
      final s = Shelf(), src = SeriesSource();
      s.add(series('1', chapters: ['a']));
      s.add(series('2', chapters: ['a']));
      src.chapters.addAll({'1': ['a', 'b'], '2': ['a', 'b']});
      src.onDetail = (id) {
        if (id == '1') s.remove('site:1');
        if (id == '2') s.stopCheck();
      };
      expect(await s.checkUpdates({'site': src}), 0);
      expect(s.contains(series('1')), isFalse);
      expect(await s.chaptersOf('site:2'), hasLength(1));
      expect(s.lastCheck, isNull, reason: 'a stopped check does not count');
    });

    test('a stopped check asks no source still waiting its turn, and ends once those asked answer', () async {
      final s = Shelf();
      final sources = <String, SeriesSource>{for (var i = 0; i < 4; i++) 's$i': SlowSource('s$i', (_) {})};
      for (var i = 0; i < 4; i++) {
        s.add(Gallery(source: 's$i', id: '1', title: 'Series', kind: 'series'));
        s.add(Gallery(source: 's$i', id: '2', title: 'Series', kind: 'series'));
      }
      sources['s1']!.onDetail = (_) => s.stopCheck();
      final asked = <String>[];
      for (final x in sources.values) {
        final before = x.onDetail;
        x.onDetail = (id) {
          asked.add('${x.id}:$id');
          before?.call(id);
        };
      }
      expect(await s.checkUpdates(sources, parallel: 2), 0);
      expect(asked, ['s0:1', 's1:1'], reason: 'the second of each was never asked, nor the sources waiting');
      expect(s.checking, isNull);
      expect(s.lastCheck, isNull);
    });

    group('with a list of updated titles', () {
      late Shelf s;
      late UpdatesSource src;
      final now = DateTime.now();
      setUp(() async {
        s = Shelf();
        src = UpdatesSource();
        for (var i = 1; i <= 6; i++) {
          s.add(series('$i', chapters: ['a']));
          src.chapters['$i'] = ['a'];
        }
        await s.checkUpdates({'site': src});
        src.asked.clear();
      });

      test('the first check asks every title, later ones only those the site lists as updated', () async {
        expect(src.pagesRead, isEmpty, reason: 'nothing was checked before');
        src.chapters['2'] = ['a', 'b'];
        src.listed = [(id: '2', updated: now), (id: '99', updated: now), (id: 'x', updated: now.subtract(const Duration(days: 5)))];
        expect(await s.checkUpdates({'site': src}), 1);
        expect(src.asked, ['2']);
        expect(src.pagesRead, [null, '2'], reason: 'it stops once the list is older than the last check');
        expect(s['site:3']!.checked, isNotNull);
      });

      test('titles checked before the oldest one listed are asked anyway', () async {
        s['site:5']!.checked = now.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
        src.perPage = 1;
        src.listed = [for (var d = 0; d < 20; d++) (id: 'n$d', updated: now.subtract(Duration(days: d)))];
        await s.checkUpdates({'site': src});
        expect(src.pagesRead, hasLength(Shelf.updatePages));
        expect(src.asked, ['5']);
      });

      test('a title edited lately, listed early with an old date, does not end the list', () async {
        s['site:3']!.checked = now.subtract(const Duration(days: 3)).millisecondsSinceEpoch;
        src.chapters['3'] = ['a', 'b'];
        src.perPage = 1;
        src.listed = [
          (id: 'n0', updated: now),
          (id: 'edited', updated: now.subtract(const Duration(days: 60))),
          (id: '3', updated: now.subtract(const Duration(days: 2))),
          for (var d = 4; d < 12; d++) (id: 'n$d', updated: now.subtract(Duration(days: d))),
        ];
        expect(await s.checkUpdates({'site': src}), 1);
        expect(src.asked, ['3']);
      });

      test('a list without dates helps only when it ends', () async {
        src.listed = [(id: '1', updated: null), (id: '2', updated: null)];
        await s.checkUpdates({'site': src});
        expect(src.asked, ['1', '2']);
        src.asked.clear();
        src.perPage = 1;
        src.listed = [for (var i = 0; i < 20; i++) (id: 'n$i', updated: null)];
        await s.checkUpdates({'site': src});
        expect(src.asked, hasLength(6));
      });

      test('a list that fails, or a title never checked, is asked as before', () async {
        src.broken = true;
        await s.checkUpdates({'site': src});
        expect(src.asked, hasLength(6));
        src.broken = false;
        src.asked.clear();
        s.add(series('7', chapters: ['a']));
        src.chapters['7'] = ['a', 'b'];
        expect(await s.checkUpdates({'site': src}), 1);
        expect(src.asked, ['7']);
      });

      test('check times survive a restart', () async {
        final t = await opened();
        await t.load();
        t.add(series('1', chapters: ['a']));
        await t.checkUpdates({'site': src});
        final at = t['site:1']!.checked;
        await t.db.flush();
        final again = await restarted();
        expect(again['site:1']!.checked, at);
      });
    });

    test('a site that fails leaves its series as they were', () async {
      final s = Shelf(), src = SeriesSource();
      s.add(series('1', chapters: ['a']));
      expect(await s.checkUpdates({'site': src}), 0);
      expect(await s.chaptersOf('site:1'), hasLength(1));
    });

    test('downloaded series join the library on a check, unless removed keeping the files', () async {
      final s = Shelf(), src = SeriesSource();
      LibraryItem saved(Gallery g) => LibraryItem(g, '/lib/${g.id}', DateTime(2026));
      final disk = [saved(series('1', chapters: ['a'])), saved(series('2', chapters: ['a'])), saved(single('3')), saved(Gallery(source: 'gone', id: '9', title: 'Gone', kind: 'series'))];
      s.add(series('2', chapters: ['a']));
      s.remove('site:2', filesKept: true);
      src.chapters.addAll({'1': ['a', 'b'], '2': ['a', 'b']});

      expect(await s.checkUpdates({'site': src}, downloaded: disk), 1);
      expect(s.entries.keys, ['site:1'], reason: 'not the one removed, a single gallery or an unknown source');
      expect(s['site:1']!.categories, isEmpty);
      expect(s.updates.single.chapter.id, 'b');

      s.add(series('2'));
      expect(s.leftOut, isEmpty, reason: 'adding it again takes it back');

      final t = Shelf()..all.check = false;
      await t.checkUpdates({'site': src}, downloaded: disk);
      expect(t.entries, isEmpty, reason: 'All is not checked');
    });

    test('auto-download follows the categories, All for titles without one', () {
      final s = Shelf();
      final c = s.addCategory('Auto')..autoDownload = true;
      s.add(series('1'), categories: [c.id]);
      s.add(series('2'));
      expect(s.autoDownloads(s['site:1']!), isTrue);
      expect(s.autoDownloads(s['site:2']!), isFalse);
      s.all.autoDownload = true;
      expect(s.autoDownloads(s['site:2']!), isTrue);
    });

    test('a check no source answered does not count, and is due again', () async {
      final s = Shelf(), a = FailingSource('a'), b = FailingSource('b');
      s.add(Gallery(source: 'a', id: '1', title: 'One', kind: 'series'));
      s.add(Gallery(source: 'b', id: '1', title: 'Two', kind: 'series'));
      expect(await s.checkUpdates({'a': a, 'b': b}), 0);
      expect(s.lastCheck, isNull);
      expect(s.unanswered, isTrue);
      expect(s.checkDue('24'), isTrue);
      expect(s.checkDue('start'), isTrue, reason: 'the check at the start is still to do');
      expect(s.checkDue('off'), isFalse);

      b.error = null;
      await s.checkUpdates({'a': a, 'b': b});
      expect(s.lastCheck, isNotNull);
      expect(s.unanswered, isFalse);
      expect(s.checkDue('start'), isFalse);
    });

    test('a site that says a title is gone did answer', () async {
      final s = Shelf(), a = FailingSource('a')..error = SourceException('gone', code: 'notFound');
      s.add(Gallery(source: 'a', id: '1', title: 'One', kind: 'series'));
      await s.checkUpdates({'a': a});
      expect(s.lastCheck, isNotNull);
      expect(s.unanswered, isFalse);
    });

    group('a source that fails', () {
      late Shelf s;
      late FailingSource a;
      late Map<String, Source> sources;
      setUp(() {
        s = Shelf();
        a = FailingSource('a');
        sources = {'a': a, 'b': FailingSource('b')..error = null};
        for (var i = 1; i <= 6; i++) {
          s.add(Gallery(source: 'a', id: '$i', title: 'A $i', kind: 'series'));
        }
        s.add(Gallery(source: 'b', id: '1', title: 'B 1', kind: 'series'));
      });

      test('three titles in a row is asked for no more, and the others are checked', () async {
        final seen = <int>[];
        s.checkProgress.addListener(() => seen.add(s.checking?.done ?? -1));
        await s.checkUpdates(sources);
        expect(a.asked, ['1', '2', '3']);
        expect((sources['b']! as FailingSource).asked, ['1']);
        expect(seen, contains(7), reason: 'the ones left count as done');
        expect(s.lastCheck, isNotNull);
      });

      test('is asked next time for the titles it never got to, so a few broken ones hold up none', () async {
        a.broken = {'1', '2', '3'};
        await s.checkUpdates(sources);
        a.asked.clear();
        await s.checkUpdates(sources);
        expect(a.asked, ['4', '5', '6', '1', '2', '3']);
      });

      test('is told with the titles left out, since when they failed, until they answer', () async {
        a.broken = {'1', '2', '3'};
        final before = DateTime.now();
        await s.checkUpdates(sources);
        expect(s.unchecked.keys, unorderedEquals(['a:1', 'a:2', 'a:3', 'a:4', 'a:5', 'a:6']));
        final since = s.unchecked['a:1']!.since;
        expect(since.isBefore(before), isFalse);

        await s.checkUpdates(sources);
        expect(s.unchecked.keys, unorderedEquals(['a:1', 'a:2', 'a:3']));
        expect(s.unchecked['a:1']!.since, since, reason: 'since the first time');

        s.remove('a:1');
        await s.refresh(Gallery(source: 'a', id: '2', title: 'A 2', kind: 'series'));
        expect(s.unchecked.keys, ['a:3'], reason: 'one left the library, one was opened and answered');
        s.all.check = false;
        expect(s.unchecked, isEmpty);
      });

      test('is asked again for some titles only, which is not a check of the library', () async {
        await s.checkUpdates(sources);
        final at = s.lastCheck;
        a
          ..asked.clear()
          ..error = null;
        await s.checkUpdates(sources, keys: {'a:2', 'a:5'});
        expect(a.asked, ['5', '2']);
        expect(s.unchecked.keys, unorderedEquals(['a:1', 'a:3', 'a:4', 'a:6']));
        expect(s.lastCheck, at);
      });

      test('with every other one tells nothing: the connection is down', () async {
        (sources['b']! as FailingSource).error = SourceException('Connection refused');
        await s.checkUpdates(sources);
        expect(s.unchecked, isEmpty);
      });

      test('now and then, or for titles gone from it, is still asked for all', () async {
        a.broken = {'1', '2', '4', '5'};
        await s.checkUpdates(sources);
        expect(a.asked, hasLength(6), reason: 'the third answered in between');
        a
          ..asked.clear()
          ..broken = null
          ..error = SourceException('gone', code: 'notFound');
        await s.checkUpdates(sources);
        expect(a.asked, hasLength(6));
      });
    });

    test('checking one category is not a check of the library', () async {
      final s = Shelf(), src = SeriesSource();
      final c = s.addCategory('A');
      s.add(series('1', chapters: ['a']), categories: [c.id]);
      s.add(series('2', chapters: ['a']));
      src.chapters.addAll({'1': ['a'], '2': ['a']});
      await s.checkUpdates({'site': src}, only: c);
      expect(src.asked, ['1']);
      expect(s.lastCheck, isNull);
      await s.checkUpdates({'site': src}, only: s.all);
      expect(s.lastCheck, isNotNull);

      await s.checkUpdates({'site': FailingSource('site')}, only: c);
      expect(s.unanswered, isTrue);
      expect(s.checkDue('start'), isFalse);
    });

    test('when a check is due', () {
      final s = Shelf();
      expect(s.checkDue('off', starting: true), isFalse);
      expect(s.checkDue('start'), isFalse);
      expect(s.checkDue('start', starting: true), isTrue);
      expect(s.checkDue('24'), isTrue);
      s.lastCheck = DateTime.now().subtract(const Duration(hours: 5));
      expect(s.checkDue('6'), isFalse);
      expect(s.checkDue('6', starting: true), isFalse);
      s.lastCheck = DateTime.now().subtract(const Duration(hours: 7));
      expect(s.checkDue('6'), isTrue);
    });

    test('titles that could not be checked survive a restart', () async {
      final s = await opened(), a = FailingSource('a')..error = SourceException('gone', code: 'notFound');
      await s.load();
      s.add(Gallery(source: 'a', id: '1', title: 'One', kind: 'series'));
      await s.checkUpdates({'a': a});
      final was = s.unchecked['a:1']!;
      await s.db.flush();
      final t = await restarted(), now = t.unchecked['a:1']!;
      expect((now.code, now.asked), ('notFound', true));
      expect(now.since.difference(was.since).inSeconds, 0);
      a.error = null;
      await t.checkUpdates({'a': a});
      await t.db.flush();
      expect((await restarted()).unchecked, isEmpty);
    });

    test('updates and category choices survive a restart', () async {
      final s = await opened();
      await s.load();
      final c = s.addCategory('A')..autoDownload = true..check = false;
      s.categoryChanged(c);
      s.add(series('1', chapters: ['a']));
      await s.refresh(series('1', chapters: ['a', 'b']));
      s.markSeen();
      s.remove('site:9', filesKept: true);
      await s.db.flush();
      final t = await restarted();
      expect(t.updates.single.chapter.id, 'b');
      expect(t.unseen, 0);
      expect((t.categories.single.check, t.categories.single.autoDownload), (false, true));
      expect(t.leftOut, {'site:9'});
    });
  });

  group('scheduled checks', () {
    ({ScheduledChecks checks, List<int> scheduled, SeriesSource src, List<String> events}) setUp(Shelf s,
        {Settings? settings, bool allowed = true, SeriesSource? source}) {
      final src = source ?? SeriesSource(), scheduled = <int>[], events = <String>[];
      final checks = ScheduledChecks(s, settings ?? Settings(),
          check: () => s.checkUpdates({'site': src}),
          flush: () async => events.add('saved'),
          schedule: scheduled.add,
          allow: () async => allowed);
      return (checks: checks, scheduled: scheduled, src: src, events: events);
    }

    test('a scheduled check says how many chapters it found and names each series once', () async {
      final s = Shelf();
      s.add(series('1', chapters: ['a']));
      s.add(series('2', chapters: ['a']));
      s.add(series('3', chapters: ['a']));
      final t = setUp(s);
      t.src.chapters.addAll({'1': ['a', 'b', 'c'], '2': ['a', 'b'], '3': ['a']});
      final n = (await t.checks.run())!;
      expect(t.events, ['saved'], reason: 'saved before it answers: Android may stop Hon right after');
      expect(n.title, '3 new chapters');
      expect(n.lines.toSet(), {'Series 1', 'Series 2'});
      expect(n.lines, hasLength(2));
    });

    test('chapters an earlier check found, or Updates already showed, are not noticed again', () async {
      final s = Shelf();
      s.add(series('1', chapters: ['a']));
      final t = setUp(s);
      t.src.chapters['1'] = ['a', 'b'];
      expect(await t.checks.run(), isNotNull);
      s.lastCheck = DateTime.now().subtract(const Duration(hours: 2));
      expect(await t.checks.run(), isNull);

      t.src.chapters['1'] = ['a', 'b', 'c'];
      s.lastCheck = DateTime.now().subtract(const Duration(hours: 2));
      expect(await t.checks.run(), isNotNull);
      s.markSeen();
      expect(t.checks.notice(), isNull);
    });

    test('a notice names five series and how many more there are', () async {
      final s = Shelf();
      final t = setUp(s);
      for (var i = 0; i < 7; i++) {
        s.add(series('$i', chapters: ['a']));
        t.src.chapters['$i'] = ['a', 'b'];
      }
      final n = (await t.checks.run())!;
      expect(n.title, '7 new chapters');
      expect(n.lines, hasLength(6));
      expect(n.lines.last, 'and 2 more');
    });

    test('a check that ended within the hour is not run again, and a running one is waited for', () async {
      final s = Shelf();
      s.add(series('1', chapters: ['a']));
      final gated = GatedSource();
      final t = setUp(s, source: gated);
      t.src.chapters['1'] = ['a', 'b'];
      final running = s.checkUpdates({'site': t.src});
      final answer = t.checks.run();
      await pumpEventQueue();
      gated.gate.complete();
      final n = await answer;
      await running;
      expect(n?.title, '1 new chapter');
      expect(t.src.asked, ['1'], reason: 'the running check was waited for, not repeated');

      t.src.chapters['1'] = ['a', 'b', 'c'];
      expect(await t.checks.run(), isNull);
      expect(t.src.asked, ['1']);
    });

    test('with notices on, the check is scheduled every few hours as chosen, and never for the other choices', () async {
      final settings = Settings();
      final t = setUp(Shelf(), settings: settings);
      expect(t.scheduled, [0]);
      settings.set('upd.notify', true);
      settings.set('upd.every', '6');
      settings.set('upd.every', 'start');
      settings.set('upd.every', '168');
      settings.set('upd.notify', false);
      await pumpEventQueue();
      expect(t.scheduled, [0, 24, 6, 0, 168, 0]);
      expect(settings.b('upd.notify'), isFalse);
    });

    test('turning notices on asks for permission, and a refusal turns them off again', () async {
      final settings = Settings();
      final t = setUp(Shelf(), settings: settings, allowed: false);
      settings.set('upd.notify', true);
      await pumpEventQueue();
      expect(settings.b('upd.notify'), isFalse);
      expect(t.scheduled.last, 0);
    });
  });
}
