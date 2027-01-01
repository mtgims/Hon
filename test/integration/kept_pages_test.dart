// Pages kept from reading, after the extension that fetched them changed.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/sources/source.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  late Harness h;
  late App a;

  Source src() => a.sources[FakeSite.extensionId]!;

  Future<Gallery> chapter() async {
    final garden = await src().detail((await src().search(SearchQuery(text: 'Moonlit'))).items.single);
    return src().detail(garden.chapterOf(garden.chapters.first));
  }

  /// As the reader asks for it.
  Future<List<int>> read(Gallery g, int i) {
    final s = src();
    return a.images.get(ImageCacheDisk.pageKey(g, i), (attempt) => s.pageUrl(g, i, attempt: attempt),
        fix: s.fixPage, check: () => s.listedPageUrl(g, i), source: s.id, by: s.codeId);
  }

  Future<void> update() async {
    h.site
      ..version = '1.1.0'
      ..sendsReferer = true;
    expect(await a.extensions.update((await a.extensions.updates()).single), isTrue);
  }

  /// A chapter whose first page was read with an extension the site answers with a notice.
  Future<Gallery> start() async {
    h = await Harness.start();
    h.site.guardsPages = true;
    a = await h.open();
    await h.install(a);
    final g = await chapter();
    expect(await read(g, 0), h.site.served(FakeSite.notice));
    return g;
  }

  test('a wrong picture kept from before an extension was fixed goes once it is, and the right one is kept', () async {
    final g = await start();
    await update();
    final page = await read(g, 0);
    expect(page, h.site.served('1/c1/1'));
    expect(page, isNot(h.site.served(FakeSite.notice)));
    h.site.hits.clear();
    expect(await read(g, 0), page);
    expect(h.site.hits.where((x) => x.startsWith('/img/')), isEmpty);
  });

  test('a download after the fix saves the right pages, not the wrong one that was read', () async {
    final g = await start();
    await update();
    a.downloads.add(g);
    await settled(a.downloads);
    expect(a.downloads.tasks.single.status, DlStatus.done, reason: a.downloads.tasks.single.error);
    final saved = await (await a.library.pages(a.library.byKey[g.key]!)).first.read();
    expect(saved, h.site.served('1/c1/1'));
    expect(saved, isNot(h.site.served(FakeSite.notice)));
  });

  test('a page kept from before an update still opens when its site is out of reach', () async {
    final g = await start();
    final kept = await read(g, 0);
    await update();
    h.site.failing['/img/'] = 503;
    expect(await read(g, 0), kept);
  });
}
