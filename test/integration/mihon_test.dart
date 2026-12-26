// A Mihon backup brought in as its page does, with a real extension for one of its sites.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library_move.dart';
import 'package:hon/core/mihon_import.dart';
import 'package:hon/core/models.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';
import '../support/mihon_file.dart';

const _nov = 1762000000000;
const _garden = '${FakeSite.extensionId}:1', _harbor = '${FakeSite.extensionId}:2';

void main() {
  // Named as the site is, by its address there, by an old address, and on a site nobody has.
  final file = mihonFile([
    mihonTitle('Moonlit Garden', url: '/series/1', categories: [0], chapters: [mihonCh(1, read: true, at: _nov), mihonCh(2, read: true, at: _nov + 1000), mihonCh(3)]),
    mihonTitle('Iron Harbor', url: '/old/77', chapters: [mihonCh(1, read: true), mihonCh(2)]),
    mihonTitle('Nobody Has This', source: 8, chapters: [mihonCh(1, read: true, at: _nov)]),
  ], categories: ['Reading'], sources: {7: 'FakeSite', 8: 'Gone Scans'});

  Future<void> found(App a) async {
    final m = a.libraryMove.value!;
    await until(m, () => !m.searching && !m.moving);
    await m.halt();
  }

  Future<Chapter?> next(App a, String key) async {
    await a.history.loadSeries(key);
    return a.chapters.progress(await a.shelf.withStoredChapters(a.shelf[key]!.gallery)).at?.entry.chapter;
  }

  test('titles whose site has an extension open right after the import, at the chapter after the last one read, and Undo takes them back', () async {
    final h = await Harness.start();
    var a = await h.open();
    await h.install(a);
    final before = a.shelf.entries.length;
    final r = await a.importMihon(await MihonImport.look(file));
    expect((r.added, r.readings), (3, 4));
    await found(a);

    expect(a.shelf.entries.keys, unorderedEquals([_garden, _harbor, 'mihon/8:/title/Nobody Has This']));
    expect([for (final id in a.shelf[_garden]!.categories) a.shelf.category(id)!.name], ['Reading']);
    expect((await next(a, _garden))!.id, 'c3');
    expect((await next(a, _harbor))!.id, 'c2');
    final s = await a.sources[FakeSite.extensionId]!.chapter(await a.shelf.withStoredChapters(a.shelf[_garden]!.gallery), 'c3');
    expect(s.pages, 4);
    await h.close(a);

    a = await h.open();
    expect((await next(a, _garden))!.id, 'c3');
    expect(await a.undoMihon(), 3);
    expect(a.shelf.entries.length, before);
    expect(a.shelf.categories, isEmpty);
    expect(await a.history.everything(), isEmpty);
    await h.close(a);
    a = await h.open();
    expect(a.shelf.entries.length, before);
  });

  test('Undo leaves a title read since the import, on its source with all its progress', () async {
    final h = await Harness.start();
    final a = await h.open();
    await h.install(a);
    await a.importMihon(await MihonImport.look(file));
    await found(a);
    final g = await a.shelf.withStoredChapters(a.shelf[_garden]!.gallery);
    a.history.record(g.chapterOf(g.chapters[2]), 1);
    a.history.record(g.chapterOf(g.chapters[0]), 3);
    expect(await a.undoMihon(), 2);
    expect(a.shelf.entries.keys, [_garden]);
    await a.history.loadSeries(_garden);
    expect(a.history.finished(g.chapterOf(g.chapters[1])), isTrue);
  });

  test('a site that does not answer leaves its titles as they are, to try again', () async {
    final h = await Harness.start();
    final a = await h.open();
    await h.install(a);
    h.site.failing['/api/'] = 503;
    await a.importMihon(await MihonImport.look(file));
    await found(a);
    expect(a.shelf.entries.keys.every((k) => k.startsWith('mihon/')), isTrue);
    h.site.failing.clear();
    final m = a.libraryMove.value!;
    expect(m.group(MoveState.missing), isEmpty);
    await m.search();
    await m.retry();
    await found(a);
    expect(a.shelf.entries.keys, containsAll([_garden, _harbor]));
  });

  test('stopped halfway by Undo, nothing of the import stays', () async {
    final h = await Harness.start();
    final a = await h.open();
    await h.install(a);
    for (final wait in [0, 5, 20, 60, 120]) {
      await a.importMihon(await MihonImport.look(file));
      await Future<void>.delayed(Duration(milliseconds: wait));
      await a.undoMihon();
      expect(a.shelf.entries, isEmpty, reason: 'after $wait ms');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect([...a.shelf.entries.keys, ...(await a.history.everything()).keys], isEmpty, reason: 'after $wait ms, later');
    }
  });
}
