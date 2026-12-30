import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';

Gallery series(int n) => Gallery(source: 'x', id: 's', title: 'Long', kind: 'series', tags: [Tag.parse('tag:a')], chapters: [
      for (var i = 0; i < n; i++) Chapter(id: 'c$i', title: '', number: (i ~/ 3).toDouble(), pages: 5),
    ]);

void main() {
  setUp(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    app.settings.set('chapters.onePerNumber', false); // the series below repeat numbers on purpose
  });

  // A series page asks for its chapters several times per frame; with thousands of chapters
  // (MangaDot's ONE PIECE lists 12,256) rebuilding them each time made scrolling stutter.
  test('a series\' chapters are worked out once until the series or its saved copy changes', () async {
    final s = series(12000);
    final first = app.chapters.of(s);
    expect(first, hasLength(12000));
    expect(app.chapters.of(s), same(first));
    expect(() => first.removeLast(), throwsUnsupportedError, reason: 'shared between callers');

    final w = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      app.chapters.of(s);
      app.chapters.missing(s);
    }
    expect(w.elapsedMilliseconds, lessThan(1500), reason: 'a hundred rebuilds of a 12,000-chapter page');

    // A download of something else showing up.
    final other = Directory('${app.library.root()}/Other')..createSync(recursive: true);
    File('${other.path}/001.png').writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    await app.library.scan();
    expect(app.chapters.of(s), same(first), reason: 'another title was saved');

    // One of its own chapters saved, as Downloads lays it out.
    final home = Directory('${app.library.root()}/Long')..createSync(recursive: true);
    File('${home.path}/info.json').writeAsStringSync(s.encode());
    final c = Directory('${home.path}/c5')..createSync();
    File('${c.path}/info.json').writeAsStringSync(s.chapterOf(s.chapters[5]).encode());
    File('${c.path}/001.png').writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    await app.library.scan();
    final again = app.chapters.of(s);
    expect(again, isNot(same(first)), reason: 'its chapter was saved');
    expect(again[5].item, isNotNull);
    expect(app.chapters.of(series(12000)), isNot(same(again)), reason: 'another series');
    s.chapters.add(const Chapter(id: 'new', title: '', number: 9999));
    expect(app.chapters.of(s), hasLength(12001), reason: 'a chapter added to the same list');
  });

  test('missing chapters leave out the ones queued', () {
    final s = series(4);
    expect(app.chapters.missing(s), 4);
    app.downloads.paused = true;
    app.downloads.add(s.chapterOf(s.chapters.first));
    expect(app.chapters.missing(s), 3);
  });

  test('where to continue follows the history, and the missing count the queue', () {
    app.sources['x'] = _Src();
    final s = series(6);
    final first = app.chapters.progress(s);
    expect(first.started, isFalse);
    expect(first.at!.entry.chapter.id, 'c0');
    expect(app.chapters.progress(s), same(first), reason: 'nothing changed');

    app.history.record(s.chapterOf(s.chapters[2]), 1);
    final read = app.chapters.progress(s);
    expect(read.started, isTrue);
    expect((read.at!.entry.chapter.id, read.at!.spot.page), ('c2', 1));

    // A page turn in the reader is quiet until the reader closes.
    app.history.record(s.chapterOf(s.chapters[2]), 4, quiet: true);
    app.history.settle();
    expect(app.chapters.progress(s).at!.entry.chapter.id, 'c3', reason: 'c2 read to its last page');

    expect(app.chapters.missing(s), 6);
    app.downloads.paused = true;
    app.downloads.add(s.chapterOf(s.chapters.last));
    expect(app.chapters.missing(s), 5);
  });

  group('chapter filter', () {
    final day = DateTime.utc(2026);
    Chapter ch(String id, double? n, {String lang = '', List<String> groups = const [], int days = 0}) =>
        Chapter(id: id, title: '', number: n, language: lang, groups: groups, posted: day.add(Duration(days: days)));
    final all = [
      ch('a1', 1, lang: 'en', groups: ['A']),
      ch('b1', 1, lang: 'en', groups: ['B'], days: 5),
      ch('a2', 2, lang: 'en', groups: ['A']),
      ch('e1', 1, lang: 'es', groups: ['C']),
      ch('x1', 1, groups: ['B']), // no language given
      ch('o', null, lang: 'en'),
    ];
    List<String> ids(ChapterFilter f, {Set<String> read = const {}, Set<String> saved = const {}}) =>
        [for (final c in pickChapters(all, f, (c) => c, isRead: (c) => read.contains(c.id), isSaved: (c) => saved.contains(c.id))) c.id];

    test('nothing hidden by default', () {
      expect(identical(pickChapters(all, const ChapterFilter(), (c) => c, isRead: (_) => false, isSaved: (_) => false), all), isTrue);
    });

    test('languages, keeping chapters whose language nobody gave', () {
      expect(ids(const ChapterFilter(languages: {'es'})), ['e1', 'x1']);
    });

    test('groups, read and downloaded', () {
      expect(ids(const ChapterFilter(hiddenGroups: {'B', ''})), ['a1', 'a2', 'e1']);
      expect(ids(const ChapterFilter(read: 'unread'), read: {'a1', 'b1'}), ['a2', 'e1', 'x1', 'o']);
      expect(ids(const ChapterFilter(read: 'read'), read: {'a1'}), ['a1']);
      expect(ids(const ChapterFilter(saved: 'saved'), saved: {'a2'}), ['a2']);
      expect(ids(const ChapterFilter(saved: 'missing'), saved: {'a2'}), ['a1', 'b1', 'e1', 'x1', 'o']);
    });

    test('one copy of each chapter: preferred, then downloaded, then the biggest group, then the newest', () {
      const en = ChapterFilter(languages: {'en'}, onePerNumber: true);
      // A and B have two chapters each among en (x1 has no language, so it stays): the newest wins.
      expect(ids(en), ['b1', 'a2', 'o']);
      expect(ids(en.copyWith(preferred: {'A'})), ['a1', 'a2', 'o']);
      expect(ids(en, saved: {'x1'}), ['a2', 'x1', 'o'], reason: 'the one downloaded, in its place');
      expect(ids(en.copyWith(hiddenGroups: {'B'})), ['a1', 'a2', 'o']);
    });

    test('one copy of each chapter: the one read, then the one opened, stays when better copies come', () {
      const en = ChapterFilter(languages: {'en'}, onePerNumber: true, preferred: {'B'});
      List<String> opened(Set<String> read, Set<String> open) =>
          [for (final c in pickChapters(all, en, (c) => c, isRead: (c) => read.contains(c.id), isOpened: (c) => open.contains(c.id), isSaved: (c) => c.id == 'x1')) c.id];
      expect(opened({}, {}), ['a2', 'x1', 'o']);
      expect(opened({'a1'}, {}), ['a1', 'a2', 'o']);
      expect(opened({}, {'a1'}), ['a1', 'a2', 'o']);
      expect(opened({'b1'}, {'a1', 'b1'}), ['b1', 'a2', 'o']);
    });

    test('one copy of each chapter: read or downloaded in one copy, the others are not unread or missing', () {
      const one = ChapterFilter(languages: {'en'}, onePerNumber: true, preferred: {'B'});
      expect(ids(one.copyWith(read: 'unread'), read: {'a1'}), ['a2', 'o']);
      expect(ids(one.copyWith(read: 'read'), read: {'a1'}), ['a1']);
      expect(ids(one.copyWith(saved: 'missing'), saved: {'a1'}), ['a2', 'o']);
      expect(ids(one.copyWith(saved: 'missing'), saved: {'b1'}, read: {'a1'}), ['a2', 'o'], reason: 'whichever copy it is');
      expect(ids(one.copyWith(saved: 'saved'), saved: {'a1'}, read: {'b1'}), ['a1'], reason: 'the file, not the copy read online');
    });

    test('defaults come from Settings; a series keeps its own until reset', () {
      final s = app.settings;
      expect(s.chapterFilterFor('x:1').active, isFalse);
      s
        ..set('chapters.languages', 'EN, pt-br')
        ..set('chapters.onePerNumber', true);
      expect(s.chapterFilterFor('x:1'), const ChapterFilter(languages: {'en', 'pt-br'}, onePerNumber: true));
      s.setChapterFilter('x:1', const ChapterFilter(read: 'unread'));
      expect(s.chapterFilterFor('x:1').read, 'unread');
      expect(s.chapterFilterFor('x:2').languages, {'en', 'pt-br'});
      expect(s.export()['chapterFilters'], {'x:1': {'read': 'unread'}}, reason: 'exported with the settings');
      s.setChapterFilter('x:1', null);
      expect(s.hasChapterFilter('x:1'), isFalse);
      expect(s.raw('chapterFilters'), isNull);
    });

    test("a series page lists, counts and continues through its filter", () {
      app.sources['x'] = _Src();
      final g = Gallery(source: 'x', id: 'f', title: 'F', kind: 'series', chapters: all);
      expect(app.chapters.shown(g), hasLength(6));
      app.settings.setChapterFilter(g.key, const ChapterFilter(languages: {'es'}));
      expect([for (final e in app.chapters.shown(g)) e.chapter.id], ['e1', 'x1']);
      expect(app.chapters.missing(g), 2);
      expect(app.chapters.progress(g).at!.entry.chapter.id, 'e1');
    });
  });
}

class _Src extends Fake implements Source {}
