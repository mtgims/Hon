// What follows a title's last chapter, asked of its site.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';

import '../support/harness.dart';

void main() {
  /// Moonlit Garden, chapters 1 to 3, in the library of a Hon just started: its page not seen yet.
  Future<(Harness, App, Gallery)> inLibrary() async {
    final h = await Harness.start();
    var a = await h.open();
    final src = await h.install(a);
    final s = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(s);
    await h.close(a);
    a = await h.open();
    return (h, a, s.chapterOf(s.chapters.last));
  }

  int asked(Harness h) => h.site.hits.where((r) => r.contains('/api/series')).length;

  test("a chapter that came out since is found at the end of the last one, and is in the library's list", () async {
    final (h, a, last) = await inLibrary();
    expect(await a.readingOn.find(last, 1), isNull);
    h.site.more = 1;
    final end = await a.readingOn.ending(last, Stop());
    expect(end.next?.label, 'Chapter 4');
    expect((await end.next!.load()).gallery.chapter, 'c4');
    expect((await a.shelf.withStoredChapters(a.shelf[last.seriesKey]!.gallery)).chapters.length, 4);
  });

  test('with none, it is up to date, and the site is not asked again at once', () async {
    final (h, a, last) = await inLibrary();
    expect((await a.readingOn.ending(last, Stop())).upToDate, isTrue);
    final n = asked(h);
    expect((await a.readingOn.ending(last, Stop())).upToDate, isTrue);
    expect(asked(h), n);
  });

  test("a site that doesn't answer is named, and nothing says it's up to date", () async {
    final (h, a, last) = await inLibrary();
    h.site.failing['/api/series'] = 500;
    final end = await a.readingOn.ending(last, Stop());
    expect((end.silent, end.upToDate, end.next), ('Fake Site', false, null));
  });

  test('turned off, the site is not asked and nothing is claimed', () async {
    final (h, a, last) = await inLibrary();
    a.settings.set('reader.askNext', false);
    final n = asked(h);
    final end = await a.readingOn.ending(last, Stop());
    expect((end.silent, end.upToDate, end.next, asked(h)), (null, false, null, n));
  });

  test('later chapters the filter hides are counted', () async {
    final (h, a, last) = await inLibrary();
    h.site.more = 2;
    a.settings.setChapterFilter(last.seriesKey, const ChapterFilter(saved: 'saved'));
    expect((await a.readingOn.ending(last, Stop())).hidden, 2);
  });

  test('a chapter list with a hole says which numbers are passed over', () async {
    final (_, a, last) = await inLibrary();
    Chapter c(int n) => Chapter(id: 'c$n', title: 'Chapter $n', number: n.toDouble(), pages: 4);
    final g = Gallery(source: last.source, id: '1', title: 'Moonlit Garden', kind: 'series', chapters: [c(1), c(2), c(5), c(6)]);
    a.series.remember(g);
    expect((await a.readingOn.find(g.chapterOf(c(2)), 1))?.missing, [(3, 4)]);
    expect((await a.readingOn.find(g.chapterOf(c(5)), -1))?.missing, [(3, 4)]);
    expect((await a.readingOn.find(g.chapterOf(c(5)), 1))?.missing, isEmpty);
    a.settings.set('chapters.gaps', false);
    expect((await a.readingOn.find(g.chapterOf(c(2)), 1))?.missing, isEmpty);
  });
}
