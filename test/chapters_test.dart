import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/chapters.dart';

Gallery series(int n) => Gallery(source: 'x', id: 's', title: 'Long', kind: 'series', tags: [Tag.parse('tag:a')], chapters: [
      for (var i = 0; i < n; i++) Chapter(id: 'c$i', title: '', number: (i ~/ 3).toDouble(), pages: 5),
    ]);

void main() {
  setUp(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });

  // A series page asks for its chapters several times per frame; with thousands of chapters
  // (MangaDot's ONE PIECE lists 12,256) rebuilding them each time made scrolling stutter.
  test('a series\' chapters are worked out once until the series or the library changes', () async {
    final s = series(12000);
    final first = chaptersOf(s);
    expect(first, hasLength(12000));
    expect(chaptersOf(s), same(first));
    expect(() => first.removeLast(), throwsUnsupportedError, reason: 'shared between callers');

    final w = Stopwatch()..start();
    for (var i = 0; i < 100; i++) {
      chaptersOf(s);
      missingChapters(s);
    }
    expect(w.elapsedMilliseconds, lessThan(1500), reason: 'a hundred rebuilds of a 12,000-chapter page');

    await app.library.scan();
    final again = chaptersOf(s);
    expect(again, isNot(same(first)), reason: 'the library changed');
    expect(chaptersOf(series(12000)), isNot(same(again)), reason: 'another series');
    s.chapters.add(const Chapter(id: 'new', title: '', number: 9999));
    expect(chaptersOf(s), hasLength(12001), reason: 'a chapter added to the same list');
  });

  test('missing chapters leave out the ones queued', () {
    final s = series(4);
    expect(missingChapters(s), 4);
    app.downloads.paused = true;
    app.downloads.add(s.chapterOf(s.chapters.first));
    expect(missingChapters(s), 3);
  });

  test('where to continue follows the history, and the missing count the queue', () {
    app.sources['x'] = _Src();
    final s = series(6);
    final first = seriesProgress(s);
    expect(first.started, isFalse);
    expect(first.at!.entry.chapter.id, 'c0');
    expect(seriesProgress(s), same(first), reason: 'nothing changed');

    app.history.record(s.chapterOf(s.chapters[2]), 1);
    final read = seriesProgress(s);
    expect(read.started, isTrue);
    expect((read.at!.entry.chapter.id, read.at!.page), ('c2', 1));

    // A page turn in the reader is quiet until the reader closes.
    app.history.record(s.chapterOf(s.chapters[2]), 4, quiet: true);
    app.history.settle();
    expect(seriesProgress(s).at!.entry.chapter.id, 'c3', reason: 'c2 read to its last page');

    expect(missingChapters(s), 6);
    app.downloads.paused = true;
    app.downloads.add(s.chapterOf(s.chapters.last));
    expect(missingChapters(s), 5);
  });
}

class _Src extends Fake implements Source {}
