// A site that moves its chapters to new addresses, with an extension that names them by address.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/query.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

const _garden = '${FakeSite.extensionId}:1';

void main() {
  test('read chapters stay read when the site lists them under new addresses, and only new ones are announced', () async {
    final h = await Harness.start();
    var a = await h.open();
    final src = await h.install(a);
    final s = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(s);
    a.history
      ..record(s.chapterOf(s.chapters[0]), 3)
      ..markRead([s.chapterOf(s.chapters[1])])
      ..record(s.chapterOf(s.chapters[2]), 2);
    a.downloads.add(s.chapterOf(s.chapters[0]));
    await settled(a.downloads);

    h.site
      ..idEnd = '-moved'
      ..more = 1;
    expect(await a.shelf.checkUpdates(a.sources), 1, reason: 'chapter 4');
    expect([for (final u in a.shelf.updates) u.chapter.id], ['c4-moved']);

    Future<void> check() async {
      await a.history.loadSeries(_garden);
      final now = await a.shelf.withStoredChapters(a.shelf[_garden]!.gallery);
      expect([for (final c in now.chapters) (c.id, a.history.finished(now.chapterOf(c)))],
          [('c1-moved', true), ('c2-moved', true), ('c3-moved', false), ('c4-moved', false)]);
      expect(a.history.of(now.chapterOf(now.chapters[2]))?.page, 2);
      expect(a.history.finished(s.chapterOf(s.chapters[0])), isTrue, reason: 'the saved copy, under its old address');
      expect(a.history.of(s.chapterOf(s.chapters[1])), isNull, reason: 'nothing left behind for a chapter that is not saved');
      expect(a.history.lastIn(_garden)?.chapter, 'c3-moved');
      expect(a.chapters.progress(now).at?.entry.chapter.id, 'c3-moved');
    }

    await check();
    await h.close(a);
    a = await h.open();
    await check();
  });
}
