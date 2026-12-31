// What the app does when a site misbehaves, or the user stops work midway, with every part real.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:extension_engine/extension_engine.dart' show OnScreen;
import 'package:path/path.dart' as p;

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

/// While [full], the disk takes no page: each write fails as Linux fails it.
final class _Disk extends IOOverrides {
  bool full = false;

  @override
  File createFile(String path) => full && path.endsWith('.part') ? _NoRoom(super.createFile(path)) : super.createFile(path);
}

class _NoRoom extends Fake implements File {
  _NoRoom(this._file);
  final File _file;
  @override
  String get path => _file.path;
  @override
  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    await _file.writeAsBytes(bytes.sublist(0, 10));
    throw FileSystemException('writeFrom failed', path, const OSError('No space left on device', 28));
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _file.delete(recursive: recursive);
}

void main() {
  Future<(Harness, dynamic, Source, Gallery)> ready(String id, {String? locked}) async {
    final h = await Harness.start();
    h.site.locked = locked;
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

  test('a page the site answers with an error says what that means, in the reader and in Downloads', () async {
    final (h, app, src, series) = await ready('3');
    app.downloads.retries = 0;
    app.net.retries = 0;
    final chapter = series.chapterOf(series.chapters.first);
    app.downloads.add(chapter);
    for (final (status, says) in [
      (401, 'the site wants you signed in (401)'),
      (403, 'the site refuses it (403)'),
      (404, 'gone from the site (404)'),
      (410, 'gone from the site (410)'),
      (500, 'the site has trouble, try again later (500)'),
      (503, 'the site has trouble, try again later (503)'),
    ]) {
      h.site.failing['/img/3/c1/'] = status;
      app.downloads.retryFailed();
      await settled(app.downloads);
      expect(app.downloads.tasks.single.error, matches(RegExp('^Page [1-9]: ${RegExp.escape(says)}\$')));
      await expectLater(app.images.get('p$status', (int attempt) => src.pageUrl(chapter, 0, attempt: attempt), source: src.id),
          throwsA(isA<NetException>().having((e) => e.message, 'message', says)));
    }
  });

  test('a page that arrives cut off is fetched again, and the chapter holds the whole one', () async {
    final (h, app, _, series) = await ready('3');
    app.downloads.retryWait = (_) => Duration.zero;
    h.site.cut['/img/3/c1/2.png'] = 1;
    app.downloads.add(series);
    await settled(app.downloads);
    final t = app.downloads.tasks.single;
    expect(t.status, DlStatus.done, reason: t.error);
    expect(t.cutPages, isEmpty);
    expect(h.site.hits.where((p) => p == '/img/3/c1/2.png'), hasLength(2));
    final cbz = File(p.join(h.libraryDir, FakeSite.extensionId, 'Paper Lanterns [3]', '001 Chapter 1.cbz'));
    final pages = [for (final f in ZipDecoder().decodeBytes(cbz.readAsBytesSync()).files) if (f.name.endsWith('.png')) f];
    expect(pages[1].content, h.site.served('3/c1/2'));
  });

  test("a page the site itself has cut off is kept once every try got the same, and the download says which", () async {
    final (h, app, _, series) = await ready('3');
    app.downloads.retryWait = (_) => Duration.zero;
    h.site.cut['/img/3/c1/2.png'] = 100;
    app.downloads.add(series);
    await settled(app.downloads);
    final t = app.downloads.tasks.single;
    expect(t.status, DlStatus.done, reason: t.error);
    expect(t.cutPages, {2});
    expect(h.site.hits.where((p) => p == '/img/3/c1/2.png'), hasLength(4));
  });

  test('a page that arrives cut off is shown but not kept, so opening it again asks for the whole one', () async {
    final (h, app, src, series) = await ready('3');
    h.site.cut['/img/3/c1/2.png'] = 1;
    Future<Uint8List> page() => app.images.get('k', (attempt) => src.pageUrl(series.chapterOf(series.chapters.first), 1, attempt: attempt), source: src.id);
    final first = await page();
    expect(await page(), h.site.served('3/c1/2'));
    expect(first.length, lessThan(h.site.served('3/c1/2')!.length));
  });

  test('chapters with the same long name are both saved', () async {
    final (h, app, _, series) = await ready('3');
    app.settings.set('dl.chapter', 'long ' * 60);
    h.site.more = 1;
    app.downloads.add(series);
    await settled(app.downloads);
    expect([for (final t in app.downloads.tasks) (t.status, t.error)], everyElement((DlStatus.done, '')));
    final saved = h.libraryFiles().where((f) => f.endsWith('.cbz'));
    expect(saved, hasLength(2));
    expect(saved.where((f) => RegExp(r'\[c[12]\]\.cbz$').hasMatch(f)), hasLength(1));
  });

  test('a download stopped before the page names changed holds each page once', () async {
    final (h, app, _, series) = await ready('3');
    final chapter = series.chapterOf(series.chapters.first);
    final int retries = app.downloads.retries;
    app.settings.set('dl.file', 'old {page}');
    app.downloads.retries = 0;
    h.site.failing['/img/3/c1/2.png'] = 503;
    app.downloads.add(chapter);
    await settled(app.downloads);
    expect(Directory(app.downloads.workRoot!).listSync(recursive: true).map((f) => p.basename(f.path)), contains('old 001.png'));
    h.site.failing.clear();
    app.settings.set('dl.file', '{page}');
    app.downloads
      ..retries = retries
      ..retryFailed();
    await settled(app.downloads);
    final cbz = File(p.join(h.libraryDir, FakeSite.extensionId, 'Paper Lanterns [3]', '001 Chapter 1.cbz'));
    expect([for (final f in ZipDecoder().decodeBytes(cbz.readAsBytesSync()).files) f.name]..sort(),
        [for (var i = 1; i <= h.site.series('3').pages; i++) '00$i.png', 'info.json']);
  });

  test('a full disk stops the queue once, says so, and goes on with the pages it has', () async {
    final disk = _Disk();
    await IOOverrides.runWithIOOverrides(() async {
      final (h, app, _, series) = await ready('1');
      final Downloads d = app.downloads;
      d
        ..retryWait = ((_) => Duration.zero)
        ..pagesAtOnce = 1;
      app.settings.set('dl.galleries', 1);
      final hold = h.site.holdPages = Completer<void>();
      d.add(series);
      await poll(() => h.site.hits.contains('/img/1/c1/1.png'));
      final before = h.site.hits.length;
      disk.full = true;
      hold.complete();
      await until(d, () => d.diskFull, within: const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(d.paused, isTrue);
      expect({for (final t in d.tasks) t.status}, {DlStatus.queued});
      expect(h.site.hits.length, before, reason: 'no page is asked for again');
      expect(Directory(d.workRoot!).listSync(recursive: true).where((f) => f.path.endsWith('.part')), isEmpty);

      disk.full = false;
      d.setPaused(false);
      await settled(d);
      expect(d.diskFull, isFalse);
      expect({for (final t in d.tasks) t.status}, {DlStatus.done});
    }, disk);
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

  test('a chapter the site keeps locked fails alone where nobody can sign in; the others go on', () async {
    final (_, app, _, series) = await ready('1', locked: 'c1');
    final Downloads downloads = app.downloads..retries = 0;
    for (final c in series.chapters) {
      downloads.add(series.chapterOf(c));
    }
    await settled(downloads, within: const Duration(seconds: 30));
    expect(downloads.wanting, isEmpty);
    expect([for (final t in downloads.tasks) (t.status, t.error)],
        [(DlStatus.failed, 'Fake Site keeps this chapter locked'), (DlStatus.done, ''), (DlStatus.done, '')]);
  });

  group('a site that wants its check passed first', () {
    /// Three chapters queued with the site guarded, and another source's download, once all have been tried.
    Future<(Harness, dynamic, Downloads, List<bool>)> waiting() async {
      final (h, app, src, series) = await ready('1');
      final shown = <bool>[];
      app.extensions.browserCheck = (String name, Uri url, List<String> cookies, {required bool show, required bool person, required bool plain, required OnScreen onScreen}) async {
        shown.add(show);
        return show && h.site.passable ? (cookies: [{'name': 'cf_clearance', 'value': FakeSite.pass}], userAgent: 'Browser/1') : null;
      };
      final Downloads downloads = app.downloads..retries = 0;
      h.site.guarded = true;
      app.sources['other'] = _Failing();
      for (final c in series.chapters) {
        downloads.add(series.chapterOf(c));
      }
      downloads.add(Gallery(source: 'other', id: '1', title: 'Other', pages: 1));
      await until(downloads, () => downloads.tasks.last.status == DlStatus.failed && !downloads.tasks.any((t) => t.status == DlStatus.running), within: const Duration(seconds: 20));
      expect(src.id, FakeSite.extensionId);
      return (h, app, downloads, shown);
    }

    test('keeps its downloads together until then, while another site\'s go on; one tries first', () async {
      final (h, app, downloads, shown) = await waiting();
      final mine = downloads.tasks.take(3).toList();
      expect([for (final t in mine) (t.status, downloads.wants(t))], List.filled(3, (DlStatus.queued, 'browserCheck')));
      expect(downloads.wanting, {FakeSite.extensionId: 'browserCheck'});
      expect(downloads.tasks.where(downloads.ready), isEmpty);
      final asked = h.site.hits.length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.site.hits.length, asked, reason: 'nothing is asked meanwhile');

      h.site.passable = false;
      app.extensions.showNextCheck(FakeSite.extensionId);
      final before = shown.length;
      downloads.tryAgain(FakeSite.extensionId);
      await until(downloads, () => downloads.wanting.isNotEmpty, within: const Duration(seconds: 20));
      expect(shown.sublist(before), [true], reason: 'one asked, not three');

      h.site.passable = true;
      app.extensions.showNextCheck(FakeSite.extensionId);
      downloads.tryAgain(FakeSite.extensionId);
      await settled(downloads, within: const Duration(seconds: 30));
      expect([for (final t in mine) (t.status, t.error)], List.filled(3, (DlStatus.done, '')));
      expect(downloads.wanting, isEmpty);
    });

    test('has them go on when the check was passed elsewhere in Hon', () async {
      final (_, app, downloads, _) = await waiting();
      app.extensions.showNextCheck(FakeSite.extensionId);
      await app.sources[FakeSite.extensionId]!.search(SearchQuery(text: 'Iron'));
      await settled(downloads, within: const Duration(seconds: 30));
      expect(downloads.tasks.take(3).map((t) => t.status).toSet(), {DlStatus.done});
    });

    test('is asked again for a download added once the waiting ones are gone', () async {
      final (h, app, downloads, _) = await waiting();
      final series = downloads.tasks.first.gallery;
      downloads.cancelUnfinished();
      h.site.guarded = false;
      downloads.add(series);
      await settled(downloads, within: const Duration(seconds: 30));
      expect(downloads.tasks.single.status, DlStatus.done);
      expect(app.library.byKey, contains(series.key));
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

  group('a source that breaks', () {
    int asked(Harness h) => h.site.hits.where((p) => p == '/repo/index.json.sig').length;
    Future<void> fails(Source src) => expectLater(src.search(SearchQuery(text: 'Iron')), throwsA(isA<SourceException>()));

    test('has its repo asked for a newer version once an hour, which comes in by itself', () async {
      final (h, app, src, _) = await ready('1');
      h.site
        ..failing['/api/'] = 500
        ..version = '1.1.0';
      final before = asked(h);
      await fails(src);
      await until(app.extensions, () => app.extensions.installed[FakeSite.extensionId]!.version == '1.1.0', within: const Duration(seconds: 20));
      await until(app.extensions, () => !app.extensions.checking);
      await fails(app.sources[FakeSite.extensionId]!);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(asked(h) - before, 1);
      h.site.failing.clear();
      expect((await app.sources[FakeSite.extensionId]!.search(SearchQuery(text: 'Iron'))).items, hasLength(1));
    });

    test('is left alone with updates off, or when its site only says no', () async {
      final (h, app, src, _) = await ready('1');
      final before = asked(h);
      await expectLater(src.detail(Gallery(source: FakeSite.extensionId, id: '99', title: 'Gone', kind: 'series')), throwsA(isA<SourceException>()));
      app.settings.set('ext.updates', 'off');
      h.site.failing['/api/'] = 500;
      await fails(src);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(asked(h), before);
    });

    test('has no update to show while its repo can\'t be reached, and nothing says so', () async {
      final (h, app, src, _) = await ready('1');
      h.site.failing['/'] = 503;
      final before = asked(h);
      await fails(src);
      await fails(src);
      await until(app.extensions, () => !app.extensions.checking);
      expect(asked(h) - before, 1);
      expect(app.extensions.checkFailed, isEmpty);
      expect(app.extensions.lastChecked, isNull);
    });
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
