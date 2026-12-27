// The library's covers once their site is out of reach, with every part real.
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/query.dart';
import 'package:path/path.dart' as p;

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  Future<Uint8List> cover(App a, String url) => a.images.get(url, (_) async => Uri.parse(url));

  test("the library's covers stay when the cache is full, and show though the site refuses this network", () async {
    final h = await Harness.start();
    var app = await h.open();
    final src = await h.install(app);
    app.settings.set('net.cacheMb', 1);
    final found = (await src.search(SearchQuery(text: ''))).items;
    final kept = found.firstWhere((g) => g.id == '1'), other = found.firstWhere((g) => g.id == '2');
    app.shelf.add(kept);
    final picture = await cover(app, kept.thumb);
    await cover(app, other.thumb);
    File file(String key) => File(p.join(app.images.dir.path, sha1.convert(key.codeUnits).toString()));
    for (final g in [kept, other]) {
      file(g.thumb).setLastModifiedSync(DateTime(2026));
    }
    file('a chapter read since').writeAsBytesSync(Uint8List(1 << 20));
    await h.close(app);

    h.site.refusing.add('/img/');
    app = await h.open();
    for (var i = 0; i < 500 && file(other.thumb).existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(file(other.thumb).existsSync(), isFalse, reason: 'the oldest goes to make room');
    expect(await cover(app, kept.thumb), picture);
    await expectLater(cover(app, other.thumb), throwsA(isA<NetworkRefused>()));

    // The site puts the cover elsewhere, where Hon can't get it.
    final moved = '${kept.thumb}?v=2';
    await app.shelf.refresh(await src.detail(kept)..thumb = moved);
    expect(app.shelf[kept.seriesKey]!.gallery.thumb, moved);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await cover(app, moved), picture, reason: 'the last one it had');

    // Out of the library, its cover is one of the cache's like any other.
    app.shelf.remove(kept.seriesKey);
    await h.close(app);
    app = await h.open();
    for (var i = 0; i < 500 && file(kept.thumb).existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(file(kept.thumb).existsSync(), isFalse);
  });

  test('a title keeps the address of its large cover, also after a list that gives only the small one', () async {
    final h = await Harness.start();
    var app = await h.open();
    final src = await h.install(app);
    final found = (await src.search(SearchQuery(text: ''))).items.firstWhere((g) => g.id == '1');
    final large = '${h.site.base}/img/1/large.png';
    expect(found.cover, large);
    app.shelf.add(found);
    await app.shelf.refresh(await src.detail(found)..cover = '');
    await h.close(app);
    app = await h.open();
    expect(app.shelf[found.seriesKey]!.gallery.cover, large);
    // A new picture: the large one of the old doesn't go with it.
    await app.shelf.refresh(await app.sources[FakeSite.extensionId]!.detail(found)..thumb = '${h.site.base}/img/2/cover.png'..cover = '');
    expect(app.shelf[found.seriesKey]!.gallery.cover, '');
  });
}
