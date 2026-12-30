import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/chapter_lists.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/history.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/library_rows.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/summaries.dart';
import 'package:hon/sources/source.dart';

class _Src extends Fake implements Source {}

void main() {
  late Directory dir;
  late Settings settings;
  late History history;
  late Library library;
  late Map<String, Source> sources;
  late ChapterLists chapters;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('hon_chapters');
    settings = Settings();
    history = History.memory(settings);
    library = Library(() => dir.path);
    sources = {'site': _Src()};
    chapters = ChapterLists(library, history, settings, Downloads(Net(), settings, library, sources), sources);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Gallery series(String id, List<Chapter> list) => Gallery(source: 'site', id: id, title: id, kind: 'series', chapters: list);
  Chapter ch(String id, double n, {String lang = ''}) => Chapter(id: id, title: '', number: n, pages: 10, language: lang);

  test('chapters come in number order whatever order the site lists them in', () {
    final s = series('a', [ch('c3', 3), ch('c1', 1), ch('c2', 2)]);
    expect([for (final e in chapters.of(s)) e.chapter.id], ['c1', 'c2', 'c3']);
  });

  group('saved chapters the site no longer lists', () {
    LibraryItem saved(Gallery s, Chapter c) => LibraryItem(s.chapterOf(c), '${dir.path}/a/${c.id}', DateTime(2026));
    void keep(Gallery s, List<Chapter> list) =>
        library.byKey[s.key] = LibraryItem(s, '${dir.path}/a', DateTime(2026), chapters: [for (final c in list) saved(s, c)]);
    List<String> ids(Gallery s) => [for (final e in chapters.of(s)) e.chapter.id];

    test('stay at their numbers', () {
      final s = series('a', [ch('c2', 2), ch('c3', 3), ch('c5', 5)]);
      keep(s, [ch('c1', 1), ch('c4', 4), ch('c3', 3), ch('c6', 6)]);
      expect(ids(s), ['c1', 'c2', 'c3', 'c4', 'c5', 'c6']);
    });

    test('go last without a number', () {
      final s = series('a', [ch('c2', 2), ch('c3', 3)]);
      keep(s, [Chapter(id: 'extra', title: 'Extra', pages: 3), ch('c1', 1)]);
      expect(ids(s), ['c1', 'c2', 'c3', 'extra']);
    });

    test('keep the order of the files when no site lists any: numbers can start over in a volume', () {
      final s = series('a', []);
      keep(s, [ch('v1c1', 1), ch('v1c2', 2), ch('v2c1', 1), ch('v2c2', 2)]);
      expect(ids(s), ['v1c1', 'v1c2', 'v2c1', 'v2c2']);
      final items = [...library.byKey[s.key]!.chapters];
      sortChapters(items, s);
      expect([for (final i in items) i.gallery.chapter], ['v1c1', 'v1c2', 'v2c1', 'v2c2']);
    });

    test('are in the same order on disk, for reading without internet', () {
      final s = series('a', [ch('c2', 2), ch('c3', 3)]);
      final items = [for (final c in [ch('c3', 3), ch('c1', 1), ch('c2', 2)]) saved(s, c)];
      sortChapters(items, s);
      expect([for (final i in items) i.gallery.chapter], ['c1', 'c2', 'c3']);
    });
  });

  test('the chapter filter decides what shows, and a filter change shows the rest again', () {
    final s = series('a', [ch('en1', 1, lang: 'en'), ch('es1', 1, lang: 'es'), ch('en2', 2, lang: 'en')]);
    settings.setChapterFilter(s.key, ChapterFilter(languages: {'en'}, onePerNumber: false));
    expect([for (final e in chapters.shown(s)) e.chapter.id], ['en1', 'en2']);
    settings.setChapterFilter(s.key, null);
    settings.set('chapters.onePerNumber', false);
    expect([for (final e in chapters.shown(s)) e.chapter.id], ['en1', 'es1', 'en2']);
  });

  test('reading continues in the chapter read last, then the next one once it is finished', () {
    final s = series('a', [ch('c1', 1), ch('c2', 2), ch('c3', 3)]);
    expect(chapters.progress(s).at?.entry.chapter.id, 'c1', reason: 'nothing read: the first');
    expect(chapters.progress(s).started, isFalse);
    history.record(s.chapterOf(s.chapters[1]), 4);
    expect(chapters.progress(s).at?.entry.chapter.id, 'c2');
    expect(chapters.progress(s).at?.spot.page, 4);
    history.record(s.chapterOf(s.chapters[1]), 9);
    expect(chapters.progress(s).at?.entry.chapter.id, 'c3', reason: 'c2 read to its last page');
    expect(chapters.progress(s).at?.spot.page, 0);
  });

  test('a chapter read to its end stays read when opened again, and Continue resumes it there', () {
    final s = series('a', [ch('c1', 1), ch('c2', 2), ch('c3', 3)]);
    Gallery c(int i) => s.chapterOf(s.chapters[i]);
    history
      ..record(c(0), 9)
      ..record(c(1), 9);
    history.record(c(1), 2);
    expect(chapters.finished(chapters.of(s)[1]), isTrue);
    expect(chapters.progress(s).at?.entry.chapter.id, 'c2');
    expect(chapters.progress(s).at?.spot.page, 2);
    history.record(c(1), 9);
    expect(chapters.progress(s).at?.entry.chapter.id, 'c3', reason: 'at its end again');
    history
      ..record(c(1), 0)
      ..markUnread([c(1)]);
    expect(chapters.finished(chapters.of(s)[1]), isFalse, reason: 'marked unread');
    history.record(c(1), 3);
    expect(chapters.finished(chapters.of(s)[1]), isFalse, reason: 'never finished since');
  });

  test('a look back at a chapter read before leaves Continue where it was; reading on from it moves along', () {
    final s = series('a', [for (var i = 1; i <= 5; i++) ch('c$i', i.toDouble())]);
    Gallery c(int n) => s.chapterOf(s.chapters[n - 1]);
    ({String chapter, int page}) at() => (chapter: chapters.progress(s).at!.entry.chapter.id, page: chapters.progress(s).at!.spot.page);
    // Two readings in the same instant have no order.
    void read(int n, int page) {
      final before = DateTime.now();
      while (!DateTime.now().isAfter(before)) {}
      history.record(c(n), page);
    }

    read(1, 9);
    read(2, 9);
    read(3, 4);
    read(1, 0);
    expect(at(), (chapter: 'c3', page: 4), reason: 'a look at chapter 1');
    read(1, 9);
    expect(at(), (chapter: 'c3', page: 4), reason: 'read to its end again');
    read(2, 1);
    expect(at(), (chapter: 'c2', page: 1), reason: 'reading ran on into chapter 2');
    read(3, 9);
    read(1, 2);
    expect(at(), (chapter: 'c4', page: 0), reason: 'chapter 3 finished, then a look back');
    read(4, 9);
    read(5, 9);
    read(1, 3);
    expect(at(), (chapter: 'c1', page: 3), reason: 'all read: reading it again');
  });

  test('a series whose source is gone and that has nothing saved has nowhere to continue', () {
    final s = Gallery(source: 'gone', id: 'a', title: 'a', kind: 'series', chapters: [ch('c1', 1)]);
    expect(chapters.readable(chapters.of(s).single), isFalse);
    expect(chapters.progress(s).at, isNull);
  });

  test('reading another series doesn\'t make a series work out its progress again', () {
    final a = series('a', [ch('c1', 1), ch('c2', 2)]), b = series('b', [ch('c1', 1)]);
    chapters.progress(a);
    final before = chapters.progressWorkedOut;
    history.record(b.chapterOf(b.chapters.single), 2);
    chapters.progress(a);
    expect(chapters.progressWorkedOut, before);
    history.record(a.chapterOf(a.chapters.first), 2);
    chapters.progress(a);
    expect(chapters.progressWorkedOut, before + 1);
  });

  test('a setting that isn\'t about chapters leaves a series\' shown chapters and gaps as worked out', () {
    final s = series('a', [ch('c1', 1), ch('c3', 3)]);
    final shown = chapters.shown(s), gaps = chapters.gaps(s), before = chapters.shownWorkedOut;
    settings.set('theme.motion', 'off');
    expect(chapters.shown(s), same(shown));
    expect(chapters.gaps(s), same(gaps));
    expect(chapters.shownWorkedOut, before);
    settings.set('chapters.gaps', false);
    expect(chapters.shown(s), isNot(same(shown)), reason: 'a chapter setting');
  });

  test('each store moves only the version of the part that changed', () {
    final shelf = Shelf();
    final a = shelf.all, before = shelf.versionOf(a.id), other = shelf.versionOf('other');
    a.sort = 'title';
    shelf.categoryChanged(a);
    expect(shelf.versionOf(a.id), isNot(before));
    expect(shelf.versionOf('other'), other);

    final chaptersBefore = settings.versionOf(Settings.chapterPart);
    settings.set('theme.motion', 'off');
    expect(settings.versionOf(Settings.chapterPart), chaptersBefore);
    settings.set('chapters.languages', 'en');
    expect(settings.versionOf(Settings.chapterPart), isNot(chaptersBefore));
    final afterSet = settings.versionOf(Settings.chapterPart);
    settings.resetAll();
    expect(settings.versionOf(Settings.chapterPart), isNot(afterSet), reason: 'everything changed');

    final x = series('x', [ch('c1', 1)]), y = series('y', [ch('c1', 1)]);
    final xv = history.versionOf(x.seriesKey), yv = history.versionOf(y.seriesKey);
    history.record(x.chapterOf(x.chapters.single), 1);
    expect(history.versionOf(x.seriesKey), isNot(xv));
    expect(history.versionOf(y.seriesKey), yv);
    history.clear();
    expect(history.versionOf(y.seriesKey), isNot(yv), reason: 'history cleared');
  });

  group('another copy of chapters the user has read', () {
    Chapter copy(String id, double n, String group, int day, {String lang = 'en'}) =>
        Chapter(id: id, title: '', number: n, pages: 10, language: lang, groups: [group], posted: DateTime(2026, 1, day));
    final first = [for (var i = 1; i <= 3; i++) copy('a$i', i.toDouble(), 'A', i)];
    final before = Gallery(source: 'site', id: 'a', title: 'a', kind: 'series', chapters: first);
    final after = Gallery(source: 'site', id: 'a', title: 'a', kind: 'series', chapters: [...first, for (var i = 1; i <= 4; i++) copy('b$i', i.toDouble(), 'B', 20 + i)]);
    List<String> ids(Gallery s) => [for (final e in chapters.shown(s)) e.chapter.id];

    test('leaves them read and Continue where it was; the new ones go by the usual choice', () {
      history
        ..record(before.chapterOf(first[0]), 9)
        ..record(before.chapterOf(first[1]), 4);
      expect(ids(after), ['a1', 'a2', 'b3', 'b4']);
      expect(chapters.finishedCount(after), 1);
      expect((chapters.progress(after).at?.entry.chapter.id, chapters.progress(after).at?.spot.page), ('a2', 4));
    });

    test('is chosen again when a chapter is opened, finished or marked, and not at each page', () {
      Gallery c(String id) => after.chapterOf(after.chapters.firstWhere((c) => c.id == id));
      expect(ids(after), ['b1', 'b2', 'b3', 'b4']);
      history.record(c('a2'), 0);
      expect(ids(after), ['b1', 'a2', 'b3', 'b4'], reason: 'opened');
      final n = chapters.shownWorkedOut;
      for (var page = 1; page < 9; page++) {
        history.record(c('a2'), page, quiet: true);
        chapters.shown(after);
      }
      history.settle();
      chapters.shown(after);
      expect(chapters.shownWorkedOut, n);
      history.record(c('b2'), 9);
      expect(ids(after), ['b1', 'b2', 'b3', 'b4'], reason: 'the other one finished');
      history
        ..record(c('a1'), 0)
        ..record(c('b1'), 0);
      expect(ids(after).first, 'b1', reason: 'both opened');
      history.record(c('a1'), 9, quiet: true);
      expect(ids(after).first, 'a1', reason: 'finished by turning its last page');
    });

    test('a chapter marked unread is unread, though several copies were read', () {
      history.markRead([for (final c in after.chapters) after.chapterOf(c)]);
      chapters.markUnread(after, [chapters.shown(after).first]);
      expect([for (final e in chapters.shown(after)) chapters.finished(e)], [false, true, true, true]);
      settings.set('chapters.onePerNumber', false);
      chapters.markUnread(after, [chapters.of(after).firstWhere((e) => e.chapter.id == 'a2')]);
      expect([for (final e in chapters.shown(after)) if (e.chapter.number == 2) chapters.finished(e)], [false, true], reason: 'each copy on its own');
    });
  });

  test('gaps are the numbers the site skips, in the languages the filter shows', () {
    final s = series('a', [ch('c1', 1, lang: 'en'), ch('c2', 2, lang: 'es'), ch('c5', 5, lang: 'en')]);
    expect(chapters.gaps(s), [(3, 4)]);
    settings.setChapterFilter(s.key, ChapterFilter(languages: {'en'}, onePerNumber: true));
    expect(chapters.gaps(s), [(2, 4)]);
  });

  group('library rows', () {
    late Shelf shelf;
    late LibraryRows rows;
    // Summaries are worked out where hon.db is: asked for, then read once they're in.
    Future<List<LibraryRow>> rowsOf(ShelfCategory c) async {
      rows.rows(c, '');
      await pumpEventQueue();
      return rows.rows(c, '');
    }

    Future<int?> unreadOf(LibraryTitle t) async {
      rows.unreadOf(t);
      await pumpEventQueue();
      return rows.unreadOf(t);
    }

    setUp(() {
      shelf = Shelf(db: history.db);
      rows = LibraryRows(shelf, library, history, Summaries(history.db, shelf, history, settings, library), settings, sources);
    });

    test('Most unread puts the title with the most unread chapters first, and the Unread filter drops the read ones', () async {
      final few = series('few', [ch('c1', 1), ch('c2', 2)]), many = series('many', [ch('c1', 1), ch('c2', 2), ch('c3', 3)]);
      final done = series('done', [ch('c1', 1)]);
      for (final g in [few, many, done]) {
        shelf.add(g);
      }
      history.record(done.chapterOf(done.chapters.single), 9);
      final c = shelf.all..sort = 'unread';
      expect([for (final r in await rowsOf(c)) (r.title.key, r.unread)], [('site:many', 3), ('site:few', 2), ('site:done', 0)]);
      c.filter['unread'] = true;
      shelf.categoryChanged(c);
      expect([for (final r in await rowsOf(c)) r.title.key], ['site:many', 'site:few']);
    });

    test('opening a chapter read before, from the one before it, leaves the unread count as it was', () async {
      final s = series('s', [ch('c1', 1), ch('c2', 2), ch('c3', 3), ch('c4', 4)]);
      shelf.add(s);
      Gallery c(int i) => s.chapterOf(s.chapters[i]);
      history
        ..record(c(0), 9)
        ..record(c(1), 9);
      final t = rows.titlesFor(shelf.all).single;
      expect(await unreadOf(t), 2);
      history
        ..record(c(0), 9)
        ..record(c(1), 0);
      expect(await unreadOf(t), 2);
    });

    test('a title\'s unread count is counted again only when its own reading changes', () async {
      final a = series('a', [ch('c1', 1), ch('c2', 2)]), b = series('b', [ch('c1', 1)]);
      shelf
        ..add(a)
        ..add(b);
      final titles = rows.titlesFor(shelf.all);
      final ta = titles.firstWhere((t) => t.key == a.seriesKey);
      expect(await unreadOf(ta), 2);
      final before = rows.summaries.worked;
      history.record(b.chapterOf(b.chapters.single), 9);
      expect(await unreadOf(ta), 2);
      expect(rows.summaries.worked, before);
      history.record(a.chapterOf(a.chapters.first), 9);
      expect(await unreadOf(ta), 1);
      expect(rows.summaries.worked, before + 1);
    });
  });
}
