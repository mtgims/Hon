// What the app does when a site misbehaves, or the user stops work midway, with every part real.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/sources/source.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

void main() {
  Future<(Harness, dynamic, Source, Gallery)> ready(String id) async {
    final h = await Harness.start();
    final app = await h.open();
    final src = await h.install(app);
    app.settings.set('dl.format', 'cbz');
    final found = await src.search(SearchQuery(text: h.site.series(id).title));
    return (h, app, src, await src.detail(found.items.single));
  }

  test('a page the site refuses fails its chapter with the reason and leaves nothing in the library; Retry finishes it once the site is back', () async {
    final (h, app, _, series) = await ready('3');
    app.settings.set('dl.retries', 0.0);
    h.site.failing['/img/3/c1/2.png'] = 503;
    app.downloads.add(series);
    await settled(app.downloads);
    final t = app.downloads.tasks.single;
    expect(t.status, DlStatus.failed);
    expect(t.error, contains('503'));
    expect(h.libraryFiles().where((f) => f.endsWith('.cbz')), isEmpty);

    h.site.failing.clear();
    app.downloads.retryFailed();
    await settled(app.downloads);
    expect(t.status, DlStatus.done);
    expect(h.libraryFiles(), contains('${FakeSite.extensionId}/Paper Lanterns [3]/001 Chapter 1.cbz'));
  });

  test('a series the site no longer has fails with the extension\'s message', () async {
    final h = await Harness.start();
    final app = await h.open();
    final src = await h.install(app);
    await expectLater(src.detail(Gallery(source: FakeSite.extensionId, id: '99', title: 'Gone', kind: 'series')),
        throwsA(predicate((e) => '$e'.contains('Not on Fake Site'))));
  });

  test('a page that never comes fails its download at the limit instead of holding it', () async {
    final (h, app, src, _) = await ready('1');
    app.settings.set('dl.retries', 0.0);
    app.net.timeout = const Duration(seconds: 1);
    final hold = h.site.holdPages = Completer<void>();
    addTearDown(hold.complete);
    final series = await src.detail((await src.search(SearchQuery(text: 'Iron'))).items.single);
    app.downloads.add(series.chapterOf(series.chapters.first));
    await settled(app.downloads, within: const Duration(seconds: 30));
    expect(app.downloads.tasks.single.status, DlStatus.failed);
    expect(app.downloads.tasks.single.error, contains('timed out'));
  });

  test('removed while its pages are on the way, a download writes nothing; paused, it finishes without fetching again', () async {
    final (h, app, _, series) = await ready('2');
    app.settings.set('dl.pages', 3.0);
    final hold = h.site.holdPages = Completer<void>();
    final chapter = series.chapterOf(series.chapters.first);
    app.downloads.add(chapter);
    await poll(() => h.site.hits.any((p) => p.startsWith('/img/2/c1/')));
    app.downloads.remove(app.downloads.tasks.single);
    hold.complete();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(h.libraryFiles(), isEmpty);

    int asked() => h.site.hits.where((p) => p.startsWith('/img/2/c1/')).length;
    final before = asked();
    final again = h.site.holdPages = Completer<void>();
    app.downloads.add(chapter);
    await poll(() => asked() == before + 3);
    final t = app.downloads.tasks.single;
    app.downloads.pause(t);
    again.complete();
    h.site.holdPages = null;
    await until(app.downloads, () => !app.downloads.tasks.any((t) => t.status == DlStatus.running));
    final fetched = asked();
    app.downloads.resume(t);
    await settled(app.downloads);
    expect(t.status, DlStatus.done);
    expect(asked(), fetched, reason: 'pages already fetched are kept');
  });

  test('a new version in the repo is found and installed, and the source keeps working', () async {
    final (h, app, src, _) = await ready('1');
    h.site.version = '1.1.0';
    final updates = await app.extensions.updates();
    expect([for (final u in updates) (u.installed.id, u.entry.version)], [(FakeSite.extensionId, '1.1.0')]);
    expect(await app.extensions.update(updates.single), isTrue);
    expect(app.extensions.installed[FakeSite.extensionId]!.version, '1.1.0');
    final found = await app.sources[FakeSite.extensionId]!.search(SearchQuery(text: 'Lanterns'));
    expect([for (final g in found.items) g.title], ['Paper Lanterns']);
    expect(src, isNot(same(app.sources[FakeSite.extensionId])), reason: 'the new code runs');
  });
}
