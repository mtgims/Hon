import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/chapters.dart';
import 'package:hon/ui/library_screen.dart';

import 'library_screen_test.dart' as l;

Gallery chapter(Gallery s, int i) => s.chapterOf(s.chapters[i]);

/// What History says about each series, worked out from every entry the slow way.
({List<String> latest, Map<String, DateTime?> last, Set<String> any}) counted() {
  final last = <String, HistoryEntry>{}, any = <String>{};
  for (final e in app.history.entries.values) {
    any.add(e.gallery.seriesKey);
    if (e.marked || e.hidden) continue;
    final was = last[e.gallery.seriesKey];
    if (was == null || e.at.isAfter(was.at)) last[e.gallery.seriesKey] = e;
  }
  final latest = last.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  return (latest: [for (final e in latest) e.gallery.key], last: {for (final k in any) k: last[k]?.at}, any: any);
}

void main() {
  testWidgets('reading one series works out no other series\' chapters or progress again', (t) async {
    await l.start(t);
    final a = l.series('a', 'Alpha', chapters: 50), b = l.series('b', 'Beta', chapters: 50);
    shownChapters(a);
    seriesProgress(a);
    final shown = shownWorkedOut, progress = progressWorkedOut;

    app.history.record(chapter(b, 0), 2);
    shownChapters(a);
    seriesProgress(a);
    expect(shownWorkedOut, shown, reason: 'reading Beta filtered Alpha\'s chapters again');
    expect(progressWorkedOut, progress, reason: 'reading Beta worked out where Alpha continues again');

    expect(seriesProgress(a).started, isFalse);
    app.history.record(chapter(a, 0), 3);
    expect(seriesProgress(a).started, isTrue, reason: 'reading Alpha itself must show');
    expect(shownWorkedOut, shown, reason: 'no read filter, so reading doesn\'t change which chapters show');
  });

  testWidgets('with the read filter on, reading the series shows its chapters again', (t) async {
    await l.start(t);
    final a = l.series('a', 'Alpha', chapters: 5);
    app.settings.setChapterFilter(a.key, app.settings.chapterFilterFor(a.key).copyWith(read: 'unread'));
    expect(shownChapters(a), hasLength(5));
    app.history.record(chapter(a, 0), 3);
    expect(shownChapters(a), hasLength(4));
  });

  testWidgets('reading rebuilds a library category only when it sorts or filters by reading', (t) async {
    await l.start(t);
    final s = [for (var i = 0; i < 5; i++) l.series('s$i', 'Title $i', chapters: 3)];
    s.forEach(app.shelf.add);
    final c = app.shelf.all;
    c.sort = 'title';
    app.shelf.changed(c);
    List<String> titles() => [for (final r in libraryRows(c, '')) r.title.gallery.title];
    expect(titles(), ['Title 0', 'Title 1', 'Title 2', 'Title 3', 'Title 4']);

    expect(rowsKey(c), rowsKey(c));
    final before = rowsKey(c);
    app.history.record(chapter(s[3], 0), 1);
    expect(rowsKey(c), before, reason: 'sorted by title, yet reading would work the rows out again');

    c.sort = 'read';
    app.shelf.changed(c);
    final read = rowsKey(c);
    app.history.record(chapter(s[1], 0), 1);
    expect(rowsKey(c), isNot(read));
    expect(titles().take(2), ['Title 1', 'Title 3']);
  });

  testWidgets('"Last read" goes by what was read, not by chapters marked read or hidden from History', (t) async {
    await l.start(t);
    final s = [for (var i = 0; i < 3; i++) l.series('s$i', 'Title $i', chapters: 3)];
    s.forEach(app.shelf.add);
    final c = app.shelf.all..sort = 'read';
    app.shelf.changed(c);
    app.history.record(chapter(s[0], 0), 1);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    app.history.record(chapter(s[1], 0), 1);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    List<String> titles() => [for (final r in libraryRows(c, '')) r.title.gallery.title];
    expect(titles(), ['Title 1', 'Title 0', 'Title 2']);

    app.history.markRead([chapter(s[2], 0), chapter(s[2], 1)]);
    expect(titles(), ['Title 1', 'Title 0', 'Title 2'], reason: 'marking chapters read counted as reading them');
    app.history.hide(s[1].seriesKey);
    expect(titles(), ['Title 0', 'Title 1', 'Title 2']);
  });

  testWidgets('History\'s per-series answers match counting every entry after every kind of change', (t) async {
    await l.start(t);
    final s = [for (var i = 0; i < 4; i++) l.series('s$i', 'Title $i', chapters: 4)];
    final h = app.history;
    var step = 0;
    Future<void> check(String what) async {
      // Every entry a different time, so the order is never a tie.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
      final want = counted();
      expect([for (final e in h.latest) e.gallery.key], want.latest, reason: 'latest after $what');
      for (final k in [for (final g in s) g.seriesKey]) {
        expect(h.lastReadIn(k), want.last[k], reason: 'last read in $k after $what');
        expect(h.anyIn(k), want.any.contains(k), reason: 'anything read in $k after $what');
      }
      step++;
    }

    h.anyIn('x'); // the summary exists from here on, as it does once the library has shown
    for (var i = 0; i < 3; i++) {
      h.record(chapter(s[i], 0), 1);
      await check('reading');
    }
    h.record(chapter(s[0], 1), 2, quiet: true);
    await check('a quiet page turn');
    h.record(chapter(s[0], 1), 3, quiet: true);
    await check('the same chapter again');
    h.markRead([chapter(s[0], 1)]);
    await check('marking the chapter read last read');
    h.markRead([chapter(s[3], 0), chapter(s[3], 1)]);
    await check('marking unopened chapters read');
    h.markUnread([chapter(s[0], 1).key]);
    await check('marking the last read unread');
    final hidden = h.hide(s[1].seriesKey);
    await check('hiding a series');
    h.unhide(hidden);
    await check('unhiding it');
    final gone = h.remove(chapter(s[2], 0).key)!;
    await check('removing a series\' only chapter');
    h.restore(gone);
    await check('putting it back');
    final before = h.put([HistoryEntry(chapter(s[1], 2), 0, DateTime(2001)), HistoryEntry(chapter(s[2], 0), 1, DateTime.now())]);
    await check('moving entries in');
    h.putBack(before);
    await check('moving them back');
    h.record(chapter(s[1], 0), 0);
    h.record(chapter(s[1], 3), 0);
    await check('reading two chapters of one series');
    h.clear();
    await check('clearing History');
    expect(step, 16);
  });
}
