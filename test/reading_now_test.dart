import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_now.dart';
import 'package:hon/core/shelf.dart';

import 'library_screen_test.dart' as l;

void main() {
  Future<List<String>> books([ShelfCategory? c]) async {
    List<LibraryRow> rows() => app.libraryRows.rows(c ?? app.shelf.all, '');
    app.readingNow.of(rows());
    await app.summaries.settled();
    return [for (final r in app.readingNow.of(rows())) r.title.gallery.title];
  }

  void read(Gallery s, int chapter, {int page = 1, required int minute}) {
    app.history.record(s.chapterOf(s.chapters[chapter - 1]), page);
    app.history.lastIn(s.key)!.at = DateTime(2026, 1, 1, 0, minute);
  }

  testWidgets('the books being read, the last read first, in the category they are in', (t) async {
    await l.start(t);
    final c = app.shelf.addCategory('Mine');
    final a = l.series('a', 'A'), b = l.series('b', 'B'), never = l.series('n', 'Never'), one = l.single('o', 'One');
    app.shelf
      ..add(a, categories: [c.id])
      ..add(b)
      ..add(never, categories: [c.id])
      ..add(one);
    read(a, 1, minute: 1);
    read(b, 2, minute: 3);
    app.history.record(one, 1);
    app.history.lastIn(one.key)!.at = DateTime(2026, 1, 1, 0, 2);
    expect(await books(), ['B', 'One', 'A']);
    expect(await books(c), ['A']);
  });

  testWidgets('a finished one leaves, and a new chapter brings it back', (t) async {
    await l.start(t);
    final a = l.series('a', 'A', chapters: 2);
    app.shelf.add(a);
    read(a, 1, page: 3, minute: 1);
    expect(await books(), ['A']);
    read(a, 2, page: 3, minute: 2);
    expect(await books(), isEmpty);
    app.sources['plain'] = l.Grown();
    expect(await app.checkUpdates(), 2);
    expect(await books(), ['A']);
  });

  testWidgets('one taken off stays off, after a restart too, until it is read on', (t) async {
    await l.start(t);
    final a = l.series('a', 'A'), b = l.series('b', 'B');
    app.shelf
      ..add(a)
      ..add(b);
    read(a, 1, minute: 1);
    read(b, 1, minute: 2);
    expect(await books(), ['B', 'A']);
    final rows = app.libraryRows.rows(app.shelf.all, '');
    List<String> now() => [for (final r in app.readingNow.of(rows)) r.title.gallery.title];
    expect(now(), ['B', 'A']);
    app.readingNow.leave(b.key);
    expect(now(), ['A']);
    expect(await books(), ['A']);
    expect(app.history.lastIn(b.key)?.page, 1, reason: 'its place stays');
    app.readingNow.putBack(b.key);
    expect(await books(), ['B', 'A']);
    expect(app.settings.raw('library.notReading'), isNull);

    app.readingNow.leave(b.key);
    app.settings.import(app.settings.export());
    expect(await books(), ['A']);
    read(b, 1, page: 2, minute: 3);
    expect(await books(), ['B', 'A']);
    expect(app.settings.raw('library.notReading'), isNull, reason: 'nothing left to remember');
  });

  testWidgets('at most ten', (t) async {
    await l.start(t);
    for (var i = 0; i < 14; i++) {
      final s = l.series('$i', 'S$i');
      app.shelf.add(s);
      read(s, 1, minute: i);
    }
    expect(await books(), [for (var i = 13; i > 3; i--) 'S$i']);
  });

  testWidgets('it goes on in the chapter it was left in, or in the next one once that is read', (t) async {
    await l.start(t);
    app.sources['plain'] = l.Grown();
    final a = l.series('a', 'A');
    app.shelf.add(a);
    LibraryTitle title() => libraryTitles(app.shelf, app.library).single;
    Future<GoesOn?> spot() async {
      app.readingNow.goesOn(title());
      await t.pumpAndSettle();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
      return app.readingNow.goesOn(title());
    }

    read(a, 1, page: 2, minute: 1);
    expect(await spot(), (chapter: 'Chapter 1', page: 2, pages: 4));
    read(a, 1, page: 3, minute: 2);
    expect(await spot(), (chapter: 'Chapter 2', page: 0, pages: 4));

    app.sources.remove('plain');
    read(a, 2, page: 1, minute: 3);
    expect(await spot(), (chapter: 'Chapter 2', page: 1, pages: 4), reason: 'without its source it still says where it was left');
  });
}
