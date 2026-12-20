import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/summaries.dart';
import 'package:path/path.dart' as p;

Gallery series(String id, int chapters) => Gallery(source: 'site', id: id, title: 'Series $id', kind: 'series', chapters: [
      for (var i = 1; i <= chapters; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 4),
    ]);

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('summaries'));
  tearDown(() async => dir.delete(recursive: true));

  // Hon as it starts: hon.db opened again, everything read from it.
  Future<({Db db, History history, Shelf shelf, Summaries summaries, Library library})> start() async {
    final db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    addTearDown(db.close);
    final settings = Settings(), history = History(db, settings), shelf = Shelf(db: db), library = Library(() => p.join(dir.path, 'books'));
    await history.load();
    await shelf.load();
    final summaries = Summaries(db, shelf, history, settings, library);
    await summaries.load();
    return (db: db, history: history, shelf: shelf, summaries: summaries, library: library);
  }

  Future<int?> unread(({Db db, History history, Shelf shelf, Summaries summaries, Library library}) h) async {
    final t = libraryTitles(h.shelf, h.library).single;
    h.summaries.of(t);
    await h.summaries.settled();
    return h.summaries.of(t)?.unread;
  }

  Future<void> quit(({Db db, History history, Shelf shelf, Summaries summaries, Library library}) h) async {
    await h.db.flush();
    await h.db.close();
  }

  test('downloads outside the library are counted where hon.db is too: a series by its saved chapters, a gallery as one', () async {
    final a = await start();
    final s = series('1', 3), one = Gallery(source: 'site', id: 'one', title: 'One', pages: 6);
    LibraryItem saved(Gallery g, {List<LibraryItem> chapters = const []}) => LibraryItem(g, p.join(dir.path, 'books', g.id), DateTime(2026), chapters: chapters);
    a.library.items = [
      saved(Gallery(source: 'site', id: '1', title: 'Series 1', kind: 'series'), chapters: [for (final c in s.chapters.take(2)) saved(s.chapterOf(c))]),
      saved(one),
    ];
    a.history
      ..record(s.chapterOf(s.chapters.first), 3)
      ..record(one, 5);
    final titles = {for (final t in savedTitles(a.shelf, a.library)) t.key: t};
    expect(titles.values.every((t) => t.entry == null), isTrue);
    for (final t in titles.values) {
      a.summaries.of(t);
    }
    await a.summaries.settled();
    expect((a.summaries.of(titles['site:1']!)?.unread, a.summaries.of(titles[one.key]!)?.unread), (1, 0));

    a.history.markUnread([one]);
    a.summaries.of(titles[one.key]!);
    await a.summaries.settled();
    expect(a.summaries.of(titles[one.key]!)?.unread, 1);
  });

  test('after a restart a title\'s unread count is read from hon.db, not counted again', () async {
    final a = await start();
    a.shelf.add(series('1', 3));
    expect(await unread(a), 3);
    await quit(a);

    final b = await start();
    expect(b.summaries.of(libraryTitles(b.shelf, b.library).single)?.unread, 3);
    expect(await unread(b), 3);
    expect(b.summaries.worked, 0);
  });

  test('reading saved before its title was counted again is counted after a restart', () async {
    final a = await start();
    final s = series('1', 3);
    a.shelf.add(s);
    expect(await unread(a), 3);
    a.history.record(s.chapterOf(s.chapters.first), 3);
    await quit(a);

    final b = await start();
    expect(await unread(b), 2);
    expect(b.summaries.worked, 1);
  });

  test('a chapter list that grew before its title was counted again is counted after a restart', () async {
    final a = await start();
    a.shelf.add(series('1', 3));
    expect(await unread(a), 3);
    await a.shelf.refresh(series('1', 5));
    await quit(a);

    final b = await start();
    expect(await unread(b), 5);
    expect(b.summaries.chaptersIn('site:1'), 5);
  });
}
