import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/shelf.dart';

import 'library_screen_test.dart' as l;

Gallery chapter(Gallery s, int i) => s.chapterOf(s.chapters[i]);

/// What History says about each series, worked out from every entry the slow way.
Future<({List<String> latest, Map<String, DateTime?> last, Set<String> any})> counted() async {
  final last = <String, Progress>{}, any = <String>{};
  for (final e in (await app.history.everything()).values) {
    any.add(e.seriesKey);
    if (e.marked || e.hidden) continue;
    final was = last[e.seriesKey];
    if (was == null || e.at.isAfter(was.at)) last[e.seriesKey] = e;
  }
  final latest = last.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  return (latest: [for (final e in latest) e.key], last: {for (final k in any) k: last[k]?.at}, any: any);
}

void main() {
  testWidgets('reading one series works out no other series\' chapters or progress again', (t) async {
    await l.start(t);
    final a = l.series('a', 'Alpha', chapters: 50), b = l.series('b', 'Beta', chapters: 50);
    app.chapters.shown(a);
    app.chapters.progress(a);
    final shown = app.chapters.shownWorkedOut, progress = app.chapters.progressWorkedOut;

    app.history.record(chapter(b, 0), 2);
    app.chapters.shown(a);
    app.chapters.progress(a);
    expect(app.chapters.shownWorkedOut, shown, reason: 'reading Beta filtered Alpha\'s chapters again');
    expect(app.chapters.progressWorkedOut, progress, reason: 'reading Beta worked out where Alpha continues again');

    expect(app.chapters.progress(a).started, isFalse);
    app.history.record(chapter(a, 0), 3);
    expect(app.chapters.progress(a).started, isTrue, reason: 'reading Alpha itself must show');
    expect(app.chapters.shownWorkedOut, shown, reason: 'no read filter, so reading doesn\'t change which chapters show');
  });

  testWidgets('with the read filter on, reading the series shows its chapters again', (t) async {
    await l.start(t);
    final a = l.series('a', 'Alpha', chapters: 5);
    app.settings.setChapterFilter(a.key, app.settings.chapterFilterFor(a.key).copyWith(read: 'unread'));
    expect(app.chapters.shown(a), hasLength(5));
    app.history.record(chapter(a, 0), 3);
    expect(app.chapters.shown(a), hasLength(4));
  });

  testWidgets('reading rebuilds a library category only when it sorts or filters by reading', (t) async {
    await l.start(t);
    final s = [for (var i = 0; i < 5; i++) l.series('s$i', 'Title $i', chapters: 3)];
    s.forEach(app.shelf.add);
    final c = app.shelf.all;
    c.sort = 'title';
    app.shelf.categoryChanged(c);
    List<String> titles() => [for (final r in app.libraryRows.rows(c, '')) r.title.gallery.title];
    expect(titles(), ['Title 0', 'Title 1', 'Title 2', 'Title 3', 'Title 4']);

    expect(app.libraryRows.keyOf(c), app.libraryRows.keyOf(c));
    final before = app.libraryRows.keyOf(c);
    app.history.record(chapter(s[3], 0), 1);
    expect(app.libraryRows.keyOf(c), before, reason: 'sorted by title, yet reading would work the rows out again');

    c.sort = 'read';
    app.shelf.categoryChanged(c);
    final read = app.libraryRows.keyOf(c);
    app.history.record(chapter(s[1], 0), 1);
    expect(app.libraryRows.keyOf(c), isNot(read));
    expect(titles().take(2), ['Title 1', 'Title 3']);
  });

  testWidgets('"Last read" goes by what was read, not by chapters marked read or hidden from History', (t) async {
    await l.start(t);
    final s = [for (var i = 0; i < 3; i++) l.series('s$i', 'Title $i', chapters: 3)];
    s.forEach(app.shelf.add);
    final c = app.shelf.all..sort = 'read';
    app.shelf.categoryChanged(c);
    app.history.record(chapter(s[0], 0), 1);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    app.history.record(chapter(s[1], 0), 1);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    List<String> titles() => [for (final r in app.libraryRows.rows(c, '')) r.title.gallery.title];
    expect(titles(), ['Title 1', 'Title 0', 'Title 2']);

    app.history.markRead([chapter(s[2], 0), chapter(s[2], 1)]);
    expect(titles(), ['Title 1', 'Title 0', 'Title 2'], reason: 'marking chapters read counted as reading them');
    await app.history.hide(s[1].seriesKey);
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
      final want = await counted(), all = await h.everything();
      expect([for (final e in h.latest) e.key], want.latest, reason: 'latest after $what');
      for (final k in [for (final g in s) g.seriesKey]) {
        expect(h.lastReadIn(k), want.last[k], reason: 'last read in $k after $what');
        expect(h.anyIn(k), want.any.contains(k), reason: 'anything read in $k after $what');
      }
      for (final g in s) {
        await h.loadSeries(g.seriesKey);
        for (final c in g.chapters) {
          expect(h.finished(g.chapterOf(c)), History.isFinished(all[g.chapterOf(c).key], c.pages),
              reason: 'chapter ${c.id} of ${g.id} finished after $what');
        }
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
    h.markUnread([chapter(s[0], 1)]);
    await check('marking the last read unread');
    final hidden = await h.hide(s[1].seriesKey);
    await check('hiding a series');
    h.unhide(s[1].seriesKey, hidden);
    await check('unhiding it');
    final gone = (await h.everything())[chapter(s[2], 0).key]!;
    h.markUnread([chapter(s[2], 0)]);
    await check('removing a series\' only chapter');
    await h.put([HistoryEntry(chapter(s[2], 0), gone.page, gone.at)]);
    await check('putting it back');
    final before = await h.put([HistoryEntry(chapter(s[1], 2), 0, DateTime(2001)), HistoryEntry(chapter(s[2], 0), 1, DateTime.now())]);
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

  testWidgets('unread counts looked up within each series match looking up every chapter\'s key', (t) async {
    await l.start(t);
    final h = app.history;
    Gallery series(String id, List<(String, double?, String)> chapters) => Gallery(
        source: 'plain', id: id, title: id, kind: 'series',
        chapters: [for (final (cid, n, lang) in chapters) Chapter(id: cid, title: '', number: n, pages: 4, language: lang)]);
    final plain = series('plain', [for (var i = 1; i <= 6; i++) ('$i', i.toDouble(), '')]);
    // Two uploads of chapter 2, listed out of order.
    final twice = series('twice', [('a', 3, ''), ('b', 2, ''), ('c', 1, ''), ('d', 2, ''), ('e', null, '')]);
    final langs = series('langs', [('1', 1, 'en'), ('2', 1, 'es'), ('3', 2, 'en'), ('4', 2, 'es')]);
    // The reading recorded no page count: the chapter's own says when it's finished.
    final counted = series('counted', [('1', 1, ''), ('2', 2, '')]);
    final one = l.single('one', 'One'), other = l.single('other', 'Other');
    for (final g in [plain, twice, langs, counted, one, other]) {
      app.shelf.add(g);
    }
    h.record(plain.chapterOf(plain.chapters[0]), 3);
    h.record(plain.chapterOf(plain.chapters[1]), 1);
    h.markRead([plain.chapterOf(plain.chapters[4])]);
    h.record(twice.chapterOf(twice.chapters[1]), 3);
    h.record(twice.chapterOf(twice.chapters[4]), 3);
    h.record(langs.chapterOf(langs.chapters[1]), 3);
    h.record(langs.chapterOf(langs.chapters[2]), 3);
    h.record(one, 3);
    await h.hide(twice.seriesKey);
    app.settings.setChapterFilter(langs.key, app.settings.chapterFilterFor(langs.key).copyWith(languages: {'es'}));
    final counted2 = Gallery.fromJson(jsonDecode(counted.chapterOf(counted.chapters[0]).encode()) as Map<String, dynamic>)..pages = 0;
    h.record(counted2, 3);

    // Worked out where hon.db is, from its rows; the expected counts by every chapter's key here.
    final titles = libraryTitles(app.shelf, app.library);
    for (final x in titles) {
      app.libraryRows.unreadOf(x);
    }
    await t.pump();
    final all = await h.everything();
    final lists = {for (final g in [plain, twice, langs, counted]) g.seriesKey: g.chapters};
    for (final x in titles) {
      final g = x.gallery, f = app.settings.chapterFilterFor(x.key);
      bool byKey(String id, int pages) => History.isFinished(all[id.isEmpty ? g.key : '${g.seriesKey}#$id'], pages);
      final want = g.isSeries ? countUnread(lists[g.seriesKey]!, f, const {}, byKey) : (byKey('', g.pages) ? 0 : 1);
      expect(app.libraryRows.unreadOf(x), want, reason: g.id);
    }
    expect([for (final x in titles) app.libraryRows.unreadOf(x)], [4, 3, 1, 1, 0, 1]);
  });
}
