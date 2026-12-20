// The app's parts together, as the app wires them, with no screens: a real JS extension
// installed from a repo over HTTP, run by QuickJS, against a site on this machine, saving to a
// real folder, and opened again from disk.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/query.dart';
import 'package:path/path.dart' as p;

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  test('a source installed from a repo finds, opens and downloads a series as CBZs, and everything is still there after a restart', () async {
    final h = await Harness.start();
    var app = await h.open();
    final src = await h.install(app);

    final found = await src.search(SearchQuery(text: 'garden'));
    expect([for (final g in found.items) g.title], ['Moonlit Garden']);

    final series = await src.detail(found.items.single);
    expect(series.isSeries, isTrue);
    expect([for (final c in series.chapters) c.title], ['Chapter 1', 'Chapter 2', 'Chapter 3']);

    app.settings.set('dl.format', 'cbz');
    expect(app.downloads.add(series), isTrue);
    await settled(app.downloads);
    expect([for (final t in app.downloads.tasks) (t.gallery.chapter, t.status, t.error)],
        [for (final c in ['c1', 'c2', 'c3']) (c, DlStatus.done, '')]);

    // One folder for the series with its details and cover, and one self-contained CBZ per
    // chapter; nothing half-written left anywhere.
    const home = '${FakeSite.extensionId}/Moonlit Garden [1]';
    expect(h.libraryFiles(), ['$home/001 Chapter 1.cbz', '$home/002 Chapter 2.cbz', '$home/003 Chapter 3.cbz', '$home/cover.png', '$home/info.json']);
    for (var c = 1; c <= 3; c++) {
      final zip = ZipDecoder().decodeBytes(File(p.join(h.libraryDir, home, '00$c Chapter $c.cbz')).readAsBytesSync());
      expect([for (final f in zip.files) f.name]..sort(), ['001.png', '002.png', '003.png', '004.png', 'info.json']);
      expect((jsonDecode(utf8.decode(zip.findFile('info.json')!.content)) as Map)['chapter'], 'c$c');
      expect(zip.findFile('001.png')!.content, h.site.served('1/c$c/1'), reason: 'page 1 is the first page the site serves');
    }

    final chapter2 = series.chapterOf(series.chapters[1]);
    app.history.record(chapter2, 2);
    await h.close(app);

    await h.site.close();
    app = await h.open();
    expect(app.sources.keys, contains(FakeSite.extensionId), reason: 'the extension stays installed');
    await app.history.loadSeries(chapter2.seriesKey);
    expect(app.history.of(chapter2)?.page, 2);
    expect(app.library.byKey.keys, containsAll([for (final c in ['c1', 'c2', 'c3']) '${FakeSite.extensionId}:1#$c']),
        reason: 'the downloads are found on disk with the site gone');
  });
}
