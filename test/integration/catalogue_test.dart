// The catalogue as the app wires it: MangaBaka and MangaUpdates answering from a site on this
// machine in their own shapes, a title's copies found on an installed source, and what was kept
// still there after a restart.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/catalogue_session.dart';
import 'package:hon/core/compare_session.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  test("a catalogue title's best copy is found on an installed source, added to the library, and known as that title after a restart", () async {
    final h = await Harness.start();
    var app = await h.open();
    await h.install(app);

    final browse = CatalogueSession(app.catalogue, const CatalogueQuery(), settings: app.settings);
    addTearDown(browse.dispose);
    await browse.more();
    expect([for (var i = 0; i < browse.count; i++) browse.at(i).title], ['Moonlit Garden', 'Iron Harbor', 'Paper Lanterns']);
    expect(browse.end, isTrue);
    final harbor = browse.at(1);
    expect(harbor.coverAt(300), '${h.site.base}/mb/cover/w360/102.jpg');

    final versions = CompareSession(harbor.seed, copies: app.copies, own: false, away: false, batch: Duration.zero);
    addTearDown(versions.dispose);
    await versions.start();
    await versions.done;
    final best = versions.compared!.ranked.first.$1;
    expect((best.source, best.title, best.chapters.length), (FakeSite.extensionId, 'Iron Harbor', 2));

    best.catalogue = harbor.key;
    app.shelf.add(best);
    expect(app.shelf.hasCatalogue(harbor.key), isTrue);
    expect(app.shelf.hasCatalogue(browse.at(0).key), isFalse);

    await h.close(app);
    app = await h.open();
    expect(app.shelf.hasCatalogue(harbor.key), isTrue);
  });

  test('a page of the catalogue seen today is shown again from the cache, without asking', () async {
    final h = await Harness.start();
    var app = await h.open();
    Future<List<String>> firstPage() async {
      final s = CatalogueSession(app.catalogue, const CatalogueQuery(sort: CatalogueSort.popular), settings: app.settings);
      await s.more();
      final titles = [for (var i = 0; i < s.count; i++) s.at(i).title];
      s.dispose();
      return titles;
    }

    expect(await firstPage(), hasLength(3));
    await h.close(app);
    app = await h.open();
    final asked = h.site.hits.where((x) => x == '/mb/v1/series/search').length;
    expect(await firstPage(), hasLength(3));
    expect(h.site.hits.where((x) => x == '/mb/v1/series/search').length, asked);
  });

  test("latest updates list the releases' series newest first, each once, looked up by MangaUpdates id", () async {
    final h = await Harness.start();
    final app = await h.open();
    final s = CatalogueSession(app.catalogue, const CatalogueQuery(sort: CatalogueSort.latestUpdates), settings: app.settings);
    addTearDown(s.dispose);
    while (!s.end) {
      await s.more();
    }
    expect([for (var i = 0; i < s.count; i++) s.at(i).title], ['Moonlit Garden', 'Iron Harbor', 'Paper Lanterns']);
    expect(h.site.hits.where((x) => x.startsWith('/mb/v1/source/manga-updates/')).toSet(),
        {for (final id in [5001, 5002, 5003]) '/mb/v1/source/manga-updates/${id.toRadixString(36)}'});
  });
}
