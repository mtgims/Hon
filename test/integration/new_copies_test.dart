// A site that lists other uploads and languages of chapters it already had.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/background.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/shelf.dart';

import '../support/harness.dart';

void main() {
  test('other uploads and languages of chapters there already are no news to Updates, its count, the notice or automatic downloads', () async {
    final h = await Harness.start();
    final a = await h.open();
    final src = await h.install(a);
    final s = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.settings.set('chapters.languages', 'en');
    a.shelf.all.autoDownload = true;
    a.shelf.categoryChanged(a.shelf.all);
    a.shelf.add(s);

    h.site.uploads.addAll({'-second': (language: 'en', group: 'Second Scans'), '-es': (language: 'es', group: 'Grupo')});
    expect(await a.shelf.checkUpdates(a.sources), 0);
    expect(a.shelf.updates, isEmpty);
    expect(a.shelf.unseen, 0);
    expect(a.downloads.tasks, isEmpty);

    h.site.more = 1;
    expect(await a.shelf.checkUpdates(a.sources), 1);
    expect([for (final u in a.shelf.shownUpdates) u.chapter.id], ['c4']);
    expect(a.shelf.unseen, 1);
    final checks = ScheduledChecks(a.shelf, a.settings, check: () async => null, flush: () async {}, schedule: (_) {}, allow: () async => true);
    addTearDown(checks.dispose);
    expect(checks.notice()?.title, '1 new chapter');
    await until(a.downloads, () => a.downloads.tasks.isNotEmpty);
    await settled(a.downloads);
    expect([for (final t in a.downloads.tasks) t.gallery.chapter], ['c4']);
  });

  test('chapters read stay read in the library, on the title and for downloads when the site adds newer copies', () async {
    final h = await Harness.start();
    final a = await h.open();
    final src = await h.install(a);
    var s = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(s);
    a.history.markRead([s.chapterOf(s.chapters[0]), s.chapterOf(s.chapters[1])]);
    a.downloads.add(s.chapterOf(s.chapters[0]));
    await settled(a.downloads);
    Future<int?> unread() async {
      a.summaries.of(LibraryTitle(s.key, entry: a.shelf[s.key], item: a.library.byKey[s.key]));
      await a.summaries.settled();
      return a.summaries.of(LibraryTitle(s.key, entry: a.shelf[s.key], item: a.library.byKey[s.key]))?.unread;
    }

    expect(await unread(), 1);
    h.site.uploads['-second'] = (language: 'en', group: 'Second Scans');
    await a.shelf.checkUpdates(a.sources);
    s = await a.shelf.withStoredChapters(a.shelf[s.key]!.gallery);
    expect(s.chapters, hasLength(6));
    expect(await unread(), 1);
    expect([for (final e in a.chapters.shown(s)) a.chapters.finished(e)], [true, true, false]);
    a.settings.setChapterFilter(s.key, a.settings.chapterFilterFor(s.key).copyWith(saved: 'missing'));
    expect([for (final c in await a.downloads.chaptersToGet(s)) c.number], [2, 3], reason: 'chapter 1 is on disk');
  });

  test('a chapter in Updates goes along to its new address, also after a restart', () async {
    final h = await Harness.start();
    var a = await h.open();
    final src = await h.install(a);
    a.shelf.add(await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single));
    h.site.more = 1;
    await a.shelf.checkUpdates(a.sources);
    h.site.idEnd = '-moved';
    expect(await a.shelf.checkUpdates(a.sources), 0);
    List<String> listed(Shelf s) => [for (final u in s.shownUpdates) u.chapter.id];
    expect(listed(a.shelf), ['c4-moved']);
    await h.close(a);
    a = await h.open();
    expect(listed(a.shelf), ['c4-moved']);
  });
}
