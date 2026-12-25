// What the app does when a site misbehaves, or the user stops work midway, with every part real.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import '../support/fake_site.dart';
import '../support/harness.dart';

class _Failing extends Source {
  /// While set, its site asks for no requests until then.
  DateTime? busy;
  var asked = 0;
  @override
  DateTime? get asksToWaitUntil => busy;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    asked++;
    throw busy == null ? SourceException('reached') : SourceException('Slow down', code: 'limit');
  }

  @override
  String get id => 'other';
  @override
  String get name => 'Other';
  @override
  dynamic noSuchMethod(Invocation i) => throw SourceException('reached');
}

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
    app.downloads.retries = 0;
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

  test('a page of a site that refuses this network is asked for once, and the download says why', () async {
    final (h, app, _, series) = await ready('3');
    h.site.refusing.add('/img/3/c1/2.png');
    app.downloads.add(series);
    await settled(app.downloads);
    final t = app.downloads.tasks.single;
    expect(t.status, DlStatus.failed);
    expect(t.error, contains('The site refuses this network'));
    expect(h.site.hits.where((p) => p == '/img/3/c1/2.png'), hasLength(1));
  });

  test('a series the site no longer has fails with the extension\'s message', () async {
    final h = await Harness.start();
    final app = await h.open();
    final src = await h.install(app);
    await expectLater(src.detail(Gallery(source: FakeSite.extensionId, id: '99', title: 'Gone', kind: 'series')),
        throwsA(predicate((e) => '$e'.contains('Not on Fake Site'))));
  });

  group('a site that asks to wait an hour', () {
    test('is asked once: its pages say so at once, and so do the extension\'s own requests', () async {
      final (h, app, src, series) = await ready('1');
      h.site.busy['/'] = 3600;
      Future<void> page(int i) => app.images.get('$i', (attempt) => src.pageUrl(series.chapterOf(series.chapters.first), i, attempt: attempt), source: src.id);
      final before = h.site.hits.length;
      final says = throwsA(isA<NetException>().having((e) => '$e', 'message', '127.0.0.1 asks to wait 60 min'));
      await expectLater(page(0).timeout(const Duration(seconds: 20)), says);
      await expectLater(page(1).timeout(const Duration(seconds: 20)), says);
      await expectLater(src.search(SearchQuery(text: 'Iron')).timeout(const Duration(seconds: 20)),
          throwsA(isA<SourceException>().having((e) => e.code, 'code', 'limit')));
      expect(h.site.hits.length - before, 1);
    });

    test('keeps its downloads queued until then, while another site\'s go on', () async {
      final (h, app, _, series) = await ready('1');
      h.site.busy['/img/1/c'] = 3600;
      final Downloads downloads = app.downloads;
      downloads.add(series);
      await until(downloads, () => downloads.tasks.isNotEmpty && downloads.tasks.every((t) => downloads.waitsUntil(t) != null), within: const Duration(seconds: 20));
      expect(downloads.tasks.map((t) => t.status).toSet(), {DlStatus.queued});
      expect(downloads.tasks, hasLength(3));
      expect(downloads.waitsUntil(downloads.tasks.first)!.difference(DateTime.now()).inMinutes, inInclusiveRange(58, 60));
      final asked = h.site.hits.length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.site.hits.length, asked, reason: 'nothing is asked meanwhile');

      app.sources['other'] = _Failing();
      downloads.add(Gallery(source: 'other', id: '1', title: 'Other', pages: 1));
      await until(downloads, () => downloads.tasks.last.status == DlStatus.failed, within: const Duration(seconds: 10));
      expect(downloads.tasks.last.error, 'reached');
    });

    test('has its downloads go on by themselves once the time has come', () async {
      final h = await Harness.start();
      final app = await h.open();
      final Downloads downloads = app.downloads;
      final src = app.sources['other'] = _Failing()..busy = DateTime.now().add(const Duration(seconds: 2));
      for (final id in ['1', '2', '3']) {
        downloads.add(Gallery(source: 'other', id: id, title: id, pages: 1));
      }
      await until(downloads, () => downloads.tasks.every((t) => downloads.waitsUntil(t) != null), within: const Duration(seconds: 1));
      final before = src.asked;
      src.busy = null;
      await settled(downloads, within: const Duration(seconds: 10));
      expect(downloads.tasks.map((t) => t.error).toSet(), {'reached'});
      expect(src.asked - before, 3);
    });
  });

  test('a page that never comes fails its download at the limit instead of holding it', () async {
    final (h, app, src, _) = await ready('1');
    app.downloads.retries = 0;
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
