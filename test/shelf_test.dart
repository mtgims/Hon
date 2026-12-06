import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/store.dart';
import 'package:path/path.dart' as p;

Gallery series(String id, {List<String> chapters = const []}) => Gallery(
    source: 'site',
    id: id,
    title: 'Series $id',
    kind: 'series',
    chapters: [for (final (i, c) in chapters.indexed) Chapter(id: c, title: '', number: i + 1.0, pages: 10)]);

Gallery single(String id) => Gallery(source: 'site', id: id, title: 'Gallery $id', pages: 5);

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
}
