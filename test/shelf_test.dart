import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/store.dart';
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
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = ''}) async {
    asked.add(cursor);
    final at = int.parse(cursor ?? '0');
    final next = at + 2 < ids.length ? '${at + 2}' : null;
    return ResultPage([for (final i in ids.skip(at).take(2)) single(i)], next: next);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('shelf'));
  tearDown(() async => dir.delete(recursive: true));

  test('starts empty', () {
    final s = Shelf();
    expect(s.entries, isEmpty);
    expect(s.categories, isEmpty);
  });

  test('keeps titles and categories across a restart', () async {
    final path = p.join(dir.path, 'library.json');
    final s = Shelf(JsonFile(path));
    final c = s.addCategory(' Reading ');
    s.add(series('1', chapters: ['a', 'b']), categories: [c.id]);
    s.add(single('2'));
    c.sort = 'title';
    s.changed(c);
    await s.file!.flush();

    final t = Shelf(JsonFile(path));
    await t.load();
    expect(t.categories.single.name, 'Reading');
    expect(t.categories.single.sort, 'title');
    expect(t.entries.keys, ['site:1', 'site:2']);
    expect(t['site:1']!.categories, [c.id]);
    expect(t['site:1']!.gallery.chapters.map((c) => c.id), ['a', 'b']);
  });

  test('an unreadable file is kept aside and the library starts empty', () async {
    final path = p.join(dir.path, 'library.json');
    await File(path).writeAsString('{not json');
    final s = Shelf(JsonFile(path));
    await s.load();
    expect(s.entries, isEmpty);
    expect(File('$path.corrupt').existsSync(), isTrue);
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

  test('refresh updates titles in the library only, and only when something changed', () {
    final s = Shelf();
    s.add(series('1', chapters: ['a']));
    var calls = 0;
    s.addListener(() => calls++);

    s.refresh(series('9', chapters: ['a']));
    expect(s.entries.keys, ['site:1']);

    s.refresh(series('1', chapters: ['a']));
    expect(calls, 0);

    s.refresh(series('1', chapters: ['a', 'b']));
    expect(calls, 1);
    expect(s['site:1']!.gallery.chapters.map((c) => c.id), ['a', 'b']);

    // A card from a search has no chapter list: the known one stays.
    s.refresh(series('1')..title = 'Renamed');
    expect(s['site:1']!.gallery.title, 'Renamed');
    expect(s['site:1']!.gallery.chapters, hasLength(2));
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

  test('import replaces the list and refuses other files', () {
    final s = Shelf();
    s.add(single('1'));
    final other = Shelf()..add(single('2'));
    s.import(other.toJson());
    expect(s.entries.keys, ['site:2']);
    expect(() => s.import({'theme.mode': 'dark'}), throwsFormatException);
    expect(s.entries.keys, ['site:2']);
  });

  group('library view', () {
    LibraryItem saved(Gallery g, {List<LibraryItem> chapters = const []}) =>
        LibraryItem(g, p.join(dir.path, g.id), DateTime(2026), chapters: chapters);

    test('merges kept and downloaded titles by series', () {
      final s = Shelf();
      final both = series('1', chapters: ['a']), keptOnly = single('2'), diskOnly = single('3');
      s.add(both);
      s.add(keptOnly);
      final disk = Library(() => dir.path)
        ..items = [saved(both.series, chapters: [saved(both.chapterOf(both.chapters.first))]), saved(diskOnly)];
      final l = {for (final t in libraryTitles(s, disk)) t.key: t};
      expect(l.keys.toSet(), {'site:1', 'site:2', 'site:3'});
      expect(l['site:1']!.downloaded && l['site:1']!.entry != null, isTrue);
      expect(l['site:2']!.downloaded, isFalse);
      expect(l['site:3']!.entry, isNull);
      expect(l['site:3']!.categories, isEmpty);
    });

    test('unread counts chapters not finished', () {
      final s = Shelf();
      final x = series('1', chapters: ['a', 'b', 'c']);
      s.add(x);
      s.add(series('2'));
      s.add(single('3'));
      final read = {'site:1#a', 'site:3'};
      bool finished(String key, int pages) => read.contains(key);
      final l = {for (final t in libraryTitles(s, Library(() => dir.path))) t.key: t};
      expect(unreadIn(l['site:1']!, finished: finished, filter: const ChapterFilter()), 2);
      expect(unreadIn(l['site:2']!, finished: finished, filter: const ChapterFilter()), isNull);
      expect(unreadIn(l['site:3']!, finished: finished, filter: const ChapterFilter()), 0);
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
      var pages = 0;
      await s.importFavorites(src, c.id, onProgress: (_, _) => pages++, cancelled: () => pages >= 1);
      expect(s.entries, hasLength(2));

      s.deleteCategory(c.id);
      final r = await s.importFavorites(src, c.id);
      expect(r.added, 0);
      expect(s.entries, hasLength(2));
    });

    test('pullImports runs kept imports for signed-in sources only, and they are saved', () async {
      final path = p.join(dir.path, 'library.json');
      final s = Shelf(JsonFile(path)), src = FavSource();
      final c = s.addCategory('Site favs')..imports.add(ShelfImport('site', keep: true));
      s.changed(c);
      src.signed = false;
      await s.pullImports({'site': src});
      expect(s.entries, isEmpty);
      src.signed = true;
      await s.pullImports({'site': src});
      expect(s.entries, hasLength(5));
      await s.file!.flush();
      final t = Shelf(JsonFile(path));
      await t.load();
      expect(t.categories.single.imports.single.keep, isTrue);
    });
  });
}
