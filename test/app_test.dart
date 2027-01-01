import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/background.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/core/reader_session.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:hon/ui/navigation.dart';

final _page = img.encodePng(img.Image(width: 2, height: 3));

class FakeSource extends Source {
  final int port;
  FakeSource(this.port);
  @override
  String get id => 'fake';
  @override
  String get name => 'Fake';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g;
  @override
  Future<Uri> pageUrl(Gallery g, int i, {int attempt = 0, bool original = false}) async =>
      Uri.parse('http://127.0.0.1:$port/${g.id}/$i.png');
  @override
  Future<ResultPage> search(q, {String? cursor, Stop? stop}) async => ResultPage([]);
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async => ResultPage([]);
  @override
  Uri webUrl(Gallery g) => Uri.parse('http://127.0.0.1/');
  @override
  Gallery? parseLink(String text) => null;
}

/// Its pages come with something to take off, once.
class _FixingSource extends FakeSource {
  _FixingSource(super.port);
  var fixed = 0;
  @override
  Future<Uint8List> fixPage(Uri url, Uint8List bytes) async {
    fixed++;
    return Uint8List.fromList([...bytes, 0]);
  }
}

/// A series whose chapter list the test can grow. Chapter 2 leaves its page count to [chapter].
class SeriesSource extends FakeSource {
  SeriesSource(super.port);
  final chapters = [
    const Chapter(id: 'c1', title: '', number: 1, pages: 2),
    const Chapter(id: 'c2', title: 'The middle', number: 2),
  ];
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    final s = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...chapters]);
    return g.chapter.isEmpty ? s : s.chapterOf(chapters.firstWhere((c) => c.id == g.chapter));
  }

  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    final g = await super.chapter(series, chapterId);
    if (g.pages == 0) g.pages = 3;
    return g;
  }

  @override
  Future<Uri> pageUrl(Gallery g, int i, {int attempt = 0, bool original = false}) async =>
      Uri.parse('http://127.0.0.1:$port/${g.id}-${g.chapter}/$i.png');
}

/// A series with its own cover on the site.
class CoveredSeriesSource extends SeriesSource {
  CoveredSeriesSource(super.port);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    final d = await super.detail(g);
    if (d.isSeries) d.thumb = 'http://127.0.0.1:$port/s1/cover.png';
    return d;
  }
}

/// A series whose details wait for [gate], as a site's rate limit makes them wait.
class HeldSeriesSource extends SeriesSource {
  HeldSeriesSource(super.port);
  final gate = Completer<void>();
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return super.detail(g);
  }
}

/// Page addresses wait for [gate]; [asked] lists the pages asked for.
class GatedPages extends FakeSource {
  GatedPages(super.port);
  final gate = Completer<void>();
  final asked = <int>[];
  @override
  Future<Uri> pageUrl(Gallery g, int i, {int attempt = 0, bool original = false}) async {
    asked.add(i);
    await gate.future;
    return super.pageUrl(g, i, attempt: attempt, original: original);
  }
}

/// A site that gives a chapter's pages as one list. The addresses to fetch are only noted.
class ListedPages extends FakeSource {
  ListedPages(super.port);
  final asked = <int>[];
  @override
  Future<Uri> pageUrl(Gallery g, int i, {int attempt = 0, bool original = false}) {
    asked.add(i);
    return Completer<Uri>().future;
  }

  @override
  Future<Uri?> listedPageUrl(Gallery g, int i) => super.pageUrl(g, i);
}

Future<App> fresh({bool persist = true}) async {
  nav = Navigation();
  final d = await Directory.systemTemp.createTemp();
  final a = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: persist);
  addTearDown(() async {
    await a.library.indexed;
    // Or its daily backup starts a minute later, in a folder that's gone.
    await a.history.db.close();
    if (d.existsSync()) d.deleteSync(recursive: true);
  });
  return a;
}

class QuerySource extends Source {
  final List<SearchQuery> asked;
  @override
  final String id, name;
  QuerySource(this.asked, {this.id = 'test', this.name = 'Test'});
  @override
  Map<String, String> get feeds => const {'': 'Search', 'popular': 'Popular'};
  @override
  Map<String, String> get sorts => const {'': 'Newest', 'top': 'Top rated'};
  @override
  final filters = [
    SearchFilter('stars', 'select', label: 'Minimum rating', fallback: '0', options: [(value: '0', label: 'Any'), (value: '4', label: '4 stars')]),
    SearchFilter('cats', 'multiselect', label: 'Categories', fallback: ['manga', 'misc'], options: [(value: 'manga', label: 'Manga'), (value: 'misc', label: 'Misc')]),
    SearchFilter('gone', 'toggle', label: 'Removed ones'),
  ];
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    asked.add(q);
    return ResultPage([]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A site and its mirror: pages fail with notFound here, and the mirror may have them.
class MirrorSource extends Source {
  @override
  final String id, name;
  @override
  final List<String> alsoOn;
  final asked = <String>[];
  MirrorSource(this.id, this.name, this.alsoOn);
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async {
    asked.add('${g.source}:${g.id}#$index');
    throw SourceException('Not available on $name.', code: 'notFound');
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FavSource extends Source {
  @override
  String get id => 'fav';
  @override
  String get name => 'Fav';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => true;
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    final pg = int.parse(cursor ?? '1');
    return ResultPage([
      for (var i = 0; i < 2; i++) Gallery(source: id, id: '${pg * 10 + i}', title: 't$pg$i', pages: 3, tags: [Tag('tag', 'name $pg')]),
    ], next: pg < 3 ? '${pg + 1}' : null);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Holds its second page until the test lets it answer.
class HeldFavSource extends FavSource {
  final hold = Completer<void>();
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    if (cursor == '2') await hold.future;
    return super.favorites(cursor: cursor, query: query, folder: folder);
  }
}

class ListSource extends Source {
  final Future<ResultPage> Function(String?) load;
  ListSource(this.load);
  @override
  String get id => 'fake';
  @override
  String get name => 'Fake';
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) => load(cursor);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('every favorite is queued once; blacklist only applies if asked', () async {
    final a = await fresh();
    final src = FavSource();
    a.settings.rules = [BlRule(pattern: 'name 2')];
    a.downloads.paused = true;
    expect(await a.downloads.syncFavorites(src), (6, 6));
    expect(await a.downloads.syncFavorites(src), (6, 0));
    a.downloads.tasks.clear();
    a.settings.set('bl.downloads', true);
    expect(await a.downloads.syncFavorites(src), (6, 4));
    await a.flush();
  });

  group('a deleted favorite', () {
    late App a;
    final src = FavSource();
    List<String> queued() => [for (final t in a.downloads.tasks) t.gallery.id];
    Future<LibraryItem> saved(Gallery g, {List<LibraryItem> chapters = const []}) async {
      final it = LibraryItem(g, '${a.root}/${g.id}', DateTime(2026), chapters: chapters);
      await Directory(it.path).create(recursive: true);
      a.library.items.add(it);
      for (final x in [it, ...chapters]) {
        a.library.byKey[x.gallery.key] = x;
      }
      return it;
    }

    setUp(() async {
      a = await fresh();
      a.sources['fav'] = src;
      a.downloads.paused = true;
      await a.deleteFiles([await saved(Gallery(source: 'fav', id: '10', title: 'read', pages: 3))]).now();
    });

    test('is left alone by the download at the start, and fetched when the user asks', () async {
      expect(await a.downloads.syncFavorites(src, auto: true), (6, 5));
      expect(queued(), isNot(contains('10')));
      a.downloads.tasks.clear();
      expect(await a.downloads.syncFavorites(src), (6, 6), reason: 'the button downloads all');
      a.downloads.tasks.clear();
      expect(await a.downloads.syncFavorites(src, auto: true), (6, 6), reason: 'the user asked for it again since');
      await a.flush();
    });

    test('comes back with Download deleted favorites again', () async {
      a.settings.set('dl.syncDeleted', true);
      expect(await a.downloads.syncFavorites(src, auto: true), (6, 6));
      await a.flush();
    });

    test('with only some chapters deleted gets its others, also when Hon was closed before it got to them', () async {
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series');
      a.shelf.noteDeleted([series.chapterOf(const Chapter(id: 'c1', title: '')).key]);
      a.downloads.add(series, auto: true);
      await a.flush();
      final d = Directory(a.settings.file!.parent.path);
      final b = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null));
      addTearDown(b.history.db.close);
      b.sources['fake'] = SeriesSource(0);
      b.downloads.addListener(() => b.downloads.tasks.any((t) => !t.gallery.isSeries) && !b.downloads.paused ? b.downloads.setPaused(true) : null);
      await b.downloads.load();
      for (var i = 0; i < 100 && b.downloads.tasks.any((t) => t.gallery.isSeries); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect([for (final t in b.downloads.tasks) t.gallery.chapter], ['c2']);
      await b.flush();
    });

    test('of a source without favorites is not kept track of', () async {
      a.sources['plain'] = FakeSource(0);
      await a.deleteFiles([await saved(Gallery(source: 'plain', id: '1', title: 'x', pages: 3))]).now();
      expect(a.shelf.deleted, {'fav:10'});
      await a.flush();
    });
  });

  test('favorites are all found before any is queued', () async {
    final a = await fresh();
    final src = FavSource();
    a.downloads.paused = true;
    final steps = <(int, int?, int)>[];
    expect(await a.downloads.syncFavorites(src, onProgress: (s, q) => steps.add((s, q, a.downloads.tasks.length))), (6, 6));
    expect(steps, [(2, null, 0), (4, null, 0), (6, null, 0), (6, 6, 6)]);

    a.downloads.tasks.clear();
    var pages = 0;
    final stop = Stop();
    expect(await a.downloads.syncFavorites(src, onProgress: (_, _) => ++pages == 2 ? stop.stop() : null, stop: stop), (4, 0));
    expect(a.downloads.tasks, isEmpty, reason: 'stopped while reading the list');

    await a.flush();
  });

  test('a page of favorites that comes in after the sync was stopped queues nothing', () async {
    final a = await fresh();
    a.downloads.paused = true;
    final src = HeldFavSource(), stop = Stop();
    final sync = a.downloads.syncFavorites(src, stop: stop);
    await pumpEventQueue();
    stop.stop();
    src.hold.complete();
    expect(await sync, (2, 0));
    expect(a.downloads.tasks, isEmpty);
    await a.flush();
  });

  test('no built-in sources, and secrets reach no host by themselves', () async {
    final a = await fresh();
    expect(a.sources, isEmpty);
    await a.secrets.set('some.key', 'SECRET');
    for (final u in ['https://example.org/', 'http://example.org/']) {
      expect(a.net.authHeaders(Uri.parse(u)), isEmpty, reason: u);
    }
    expect(jsonEncode(a.settings.export()), isNot(contains('SECRET')));
    await a.flush();
  });

  group('downloads', () {
    late HttpServer server;
    var hits = 0, covers = 0;
    // Gallery "broken" always answers 500; "flaky" does for its first [flaky] requests.
    var flaky = 0;
    // Set: series covers wait for it, then fail.
    Completer<void>? coverGate;
    // Set: pages after the first wait for it.
    Completer<void>? pageGate;
    setUp(() async {
      HttpOverrides.global = null;
      hits = covers = flaky = 0;
      coverGate = pageGate = null;
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((r) async {
        if (r.uri.path.endsWith('/cover.png')) {
          covers++;
          if (coverGate case final g?) {
            await g.future;
            r.response.statusCode = 404;
            await r.response.close();
            return;
          }
        }
        hits++;
        if (r.uri.pathSegments.first case 'broken' || 'flaky' when r.uri.pathSegments.first == 'broken' || flaky-- > 0) {
          r.response.statusCode = 500;
          await r.response.close();
          return;
        }
        if (pageGate case final g? when hits > 1) await g.future;
        await Future.delayed(const Duration(milliseconds: 40));
        r.response.add(_page);
        await r.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Future<void> settle(App a) async {
      for (var i = 0; i < 400 && a.downloads.tasks.any((t) => t.status.index < DlStatus.failed.index); i++) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
      await a.flush();
    }

    test('pages read just before are not fetched again for a download, nor put together twice; an original is', () async {
      final a = await fresh();
      final src = a.sources['fake'] = _FixingSource(server.port);
      Gallery g(String id) => Gallery(source: 'fake', id: id, title: id, pages: 3);
      Future<Uint8List> read(Gallery g, int i) =>
          a.images.get(ImageCacheDisk.pageKey(g, i), (attempt) => src.pageUrl(g, i, attempt: attempt), fix: src.fixPage, source: 'fake');
      final seen = [for (var i = 0; i < 2; i++) await read(g('1'), i)];
      expect((hits, src.fixed), (2, 2));
      a.downloads.add(g('1'));
      await settle(a);
      expect(a.downloads.tasks.single.status, DlStatus.done, reason: a.downloads.tasks.single.error);
      expect((hits, src.fixed), (3, 3));
      final saved = [for (final page in (await a.library.pages(a.library.byKey[g('1').key]!)).take(2)) await page.read()];
      expect(saved, seen);

      a.settings.set('dl.original', true);
      await read(g('2'), 0);
      hits = 0;
      a.downloads.add(g('2'));
      await settle(a);
      expect(hits, 3);
    });

    test('pause + immediate resume never downloads a page twice', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.add(Gallery(source: 'fake', id: '1', title: 'G', pages: 36));
      final t = a.downloads.tasks.single;
      for (var i = 0; i < 4; i++) {
        await Future.delayed(const Duration(milliseconds: 60));
        a.downloads
          ..pause(t)
          ..resume(t);
      }
      await settle(a);
      expect(t.status, DlStatus.done, reason: t.error);
      expect(hits, 36);
      expect(a.library.byKey.keys, ['fake:1']);
    });

    // Every page that showed a download, and every chapter row, was built again for each page done.
    test("pages done tell their task and the progress, not everyone watching downloads", () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      final g = Gallery(source: 'fake', id: '1', title: 'G', pages: 36), other = Gallery(source: 'fake', id: '2', title: 'H', pages: 1);
      var whole = 0, own = 0, progress = 0, others = 0;
      a.downloads.addListener(() => whole++);
      a.downloads.part(g.key).addListener(() => own++);
      a.downloads.part(other.key).addListener(() => others++);
      a.downloads.progressPart.addListener(() => progress++);
      a.downloads.add(g);
      await settle(a);
      expect(a.downloads.tasks.single.status, DlStatus.done);
      expect(own, greaterThanOrEqualTo(3), reason: 'pages done come in for 36 pages at a time');
      expect(progress, own);
      expect(others, 0);
      expect(whole, lessThanOrEqualTo(3), reason: 'queued, started, ended');
    });

    for (final fmt in ['folder', 'cbz']) {
      test('two galleries mapped to one $fmt: second fails, first survives', () async {
        final a = await fresh();
        a.sources['fake'] = FakeSource(server.port);
        a.settings
          ..set('dl.folder', '{title}')
          ..set('dl.format', fmt);
        a.downloads.add(Gallery(source: 'fake', id: '1', title: 'Same', pages: 2));
        await settle(a);
        a.downloads.add(Gallery(source: 'fake', id: '2', title: 'Same', pages: 2));
        await settle(a);
        expect(a.downloads.tasks.map((t) => t.status), [DlStatus.done, DlStatus.failed]);
        expect(a.downloads.tasks.last.error, contains('{id}'));
        expect(a.library.byKey.keys, ['fake:1']);
      });
    }

    test("a title of the user's own leaves the library with its last file; a site's can be downloaded again", () async {
      final a = await fresh();
      Directory make(String path, [Gallery? info]) {
        final d = Directory('${a.library.root()}/$path')..createSync(recursive: true);
        if (info != null) File('${d.path}/info.json').writeAsStringSync(jsonEncode(info.toJson()));
        return d;
      }

      for (final x in ['Own', 'site']) {
        File('${make(x, x == 'site' ? Gallery(source: 'fake', id: '9', title: 'Site', pages: 1) : null).path}/1.png').writeAsBytesSync(const [1]);
      }
      final series = Gallery(source: 'local', id: 's', title: 'Series', kind: 'series');
      make('Series', series);
      for (final n in ['1', '2']) {
        File('${make('Series/$n', Gallery(source: 'local', id: 's', title: 'Series', pages: 1, chapter: n, kind: 'chapter')).path}/1.png').writeAsBytesSync(const [1]);
      }
      await a.library.scan();
      LibraryItem of(String title) => a.library.items.singleWhere((i) => i.gallery.title == title);
      for (final it in a.library.items) {
        a.shelf.add(it.gallery);
      }
      expect(a.shelf.entries, hasLength(3));

      await a.deleteFiles([of('Own')]).now();
      await a.deleteFiles([of('Site')]).now();
      final chapters = [...of('Series').chapters];
      await a.deleteFiles([chapters.first]).now();
      expect({for (final e in a.shelf.entries.values) e.gallery.title}, {'Site', 'Series'});
      await a.deleteFiles([chapters.last]).now();
      expect({for (final e in a.shelf.entries.values) e.gallery.title}, {'Site'});
    });

    test('a CBZ download is one file that keeps its details when moved', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings
        ..set('dl.folder', '{title} [{id}]')
        ..set('dl.format', 'cbz');
      a.downloads.add(Gallery(source: 'fake', id: '7', title: 'Moved', pages: 2));
      await settle(a);
      final root = Directory(a.library.root());
      expect(root.listSync().map((e) => p.basename(e.path)), ['Moved [7].cbz']);
      await Directory('${root.path}/elsewhere').create();
      await File('${root.path}/Moved [7].cbz').rename('${root.path}/elsewhere/renamed.cbz');
      await a.library.scan();
      final it = a.library.byKey['fake:7']!;
      expect(it.gallery.title, 'Moved');
      expect(await a.library.cover(it), isA<ZipPage>(), reason: 'read from inside, not copied beside the archive');
      expect((await a.library.pages(it)).length, 2);
      expect(Directory('${root.path}/elsewhere').listSync().length, 1);
    });

    Future<void> started(App a) async {
      for (var i = 0; i < 200 && hits == 0; i++) {
        await Future.delayed(const Duration(milliseconds: 5));
      }
      expect(hits, greaterThan(0), reason: 'the first page is on its way');
      await Future.delayed(const Duration(milliseconds: 60));
    }

    List<String> under(String dir) => Directory(dir).existsSync()
        ? [for (final e in Directory(dir).listSync(recursive: true)) p.relative(e.path, from: dir)]
        : [];

    test('an unfinished CBZ fills the cache; the library only ever gets the archive', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings
        ..set('dl.folder', '{source}/{title} [{id}]')
        ..set('dl.format', 'cbz');
      a.downloads.pagesAtOnce = 1;
      final gate = pageGate = Completer<void>();
      a.downloads.add(Gallery(source: 'fake', id: '7', title: 'Busy', pages: 6));
      await started(a);
      final root = a.library.root(), work = a.downloads.workRoot!;
      for (var i = 0; i < 500 && !under(work).any((f) => f.endsWith('.png')); i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(under(work).where((f) => f.endsWith('.png')), isNotEmpty);
      expect(under(root), isEmpty);
      gate.complete();
      await settle(a);
      expect(a.downloads.tasks.single.status, DlStatus.done, reason: a.downloads.tasks.single.error);
      expect(under(root), ['fake', 'fake/Busy [7].cbz']);
      expect(under(work), isEmpty);
      expect((await a.library.pages(a.library.byKey['fake:7']!)).length, 6);
    });

    test("a removed CBZ download drops the cache's pages; a paused one keeps them", () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings.set('dl.format', 'cbz');
      a.downloads.pagesAtOnce = 1;
      a.downloads.add(Gallery(source: 'fake', id: '1', title: 'Kept', pages: 20));
      a.downloads.add(Gallery(source: 'fake', id: '2', title: 'Gone', pages: 20));
      await started(a);
      final [kept, gone] = a.downloads.tasks;
      a.downloads
        ..pause(kept)
        ..remove(gone);
      await Future.delayed(const Duration(milliseconds: 200));
      final work = a.downloads.workRoot!;
      expect(under(work).where((f) => f.endsWith('.png')).map(p.dirname).toSet(), {sha1.convert(utf8.encode('fake:1')).toString()});
      expect(under(a.library.root()), isEmpty);
    });

    test('a CBZ an older version started in the library finishes there', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings
        ..set('dl.folder', '{title}')
        ..set('dl.format', 'cbz');
      final old = Directory('${a.library.root()}/Old')..createSync(recursive: true);
      File('${old.path}/.incomplete').writeAsStringSync('fake:3');
      File('${old.path}/001.png').writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4, 5, 6, 7, 8]);
      a.downloads.add(Gallery(source: 'fake', id: '3', title: 'Old', pages: 3));
      await settle(a);
      expect(hits, 2, reason: 'the page already there is kept');
      expect(under(a.library.root()), ['Old.cbz']);
    });

    for (final fmt in ['folder', 'cbz']) {
      test('a series downloads its chapters into one folder ($fmt), then only new ones', () async {
        final a = await fresh();
        final src = SeriesSource(server.port);
        a.sources['fake'] = src;
        a.settings
          ..set('dl.folder', '{title} [{id}]')
          ..set('dl.format', fmt);
        expect(a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series')), isTrue);
        await settle(a);
        expect(a.downloads.tasks.map((t) => (t.gallery.key, t.status, t.error)),
            [('fake:s1#c1', DlStatus.done, ''), ('fake:s1#c2', DlStatus.done, '')]);
        expect(hits, 5, reason: 'chapter 2 learned its 3 pages from chapter()');
        final home = Directory('${a.library.root()}/Series [s1]');
        final names = home.listSync().map((e) => p.basename(e.path)).toSet();
        expect(names, fmt == 'cbz' ? {'info.json', '001 Chapter 1.cbz', '002 The middle.cbz'} : {'info.json', '001 Chapter 1', '002 The middle'});
        final info = Gallery.fromJson(jsonDecode(File('${home.path}/info.json').readAsStringSync()) as Map<String, dynamic>);
        expect((info.isSeries, info.chapters.length), (true, 2));

        final series = a.library.items.single;
        expect(series.isSeries, isTrue);
        expect(series.chapters.map((c) => c.gallery.key), ['fake:s1#c1', 'fake:s1#c2']);
        expect(a.library.byKey.keys.toSet(), {'fake:s1', 'fake:s1#c1', 'fake:s1#c2'});
        expect(await a.library.cover(series), isNotNull);
        expect((await a.library.pages(series.chapters.last)).length, 3);

        // A new chapter appears: adding the series again fetches only that one.
        src.chapters.add(const Chapter(id: 'c3', title: '', number: 3, pages: 1));
        a.downloads.clearDone();
        expect(a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series')), isTrue);
        await settle(a);
        expect(hits, 6);
        expect(a.library.items.single.chapters.length, 3);

        // Deleting chapters; the last one takes the series folder with it.
        for (final c in [...a.library.items.single.chapters]) {
          await a.library.delete(c);
        }
        expect(a.library.items, isEmpty);
        expect(a.library.byKey, isEmpty);
        expect(home.existsSync(), isFalse);
      });
    }

    test('a series saved as folders goes on as CBZ, the default, in the same folder, and keeps the old chapters as they are', () async {
      final a = await fresh();
      final src = SeriesSource(server.port);
      a.sources['fake'] = src;
      a.settings
        ..set('dl.folder', '{title} [{id}]')
        ..set('dl.format', 'folder');
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series');
      a.downloads.add(series);
      await settle(a);
      final before = hits;
      a.settings.set('dl.format', null);
      src.chapters.add(const Chapter(id: 'c3', title: '', number: 3, pages: 1));
      a.downloads
        ..clearDone()
        ..add(series);
      await settle(a);
      expect(hits - before, 1, reason: 'only the new chapter is fetched');
      expect(Directory('${a.library.root()}/Series [s1]').listSync().map((e) => p.basename(e.path)).toSet(),
          {'info.json', '001 Chapter 1', '002 The middle', '003 Chapter 3.cbz'});
      final saved = a.library.items.single;
      expect(saved.chapters.map((c) => c.gallery.key), ['fake:s1#c1', 'fake:s1#c2', 'fake:s1#c3']);
      expect([for (final c in saved.chapters) (await a.library.pages(c)).length], [2, 3, 1]);
    });

    test("downloading a series fetches only the chapters its filter shows", () async {
      final a = await fresh();
      final src = SeriesSource(server.port);
      src.chapters
        ..[0] = const Chapter(id: 'c1', title: '', number: 1, pages: 2, language: 'en')
        ..[1] = const Chapter(id: 'c2', title: 'The middle', number: 2, language: 'es');
      a.sources['fake'] = src;
      a.settings
        ..set('dl.folder', '{title} [{id}]')
        ..setChapterFilter('fake:s1', const ChapterFilter(languages: {'en'}));
      expect(a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series')), isTrue);
      await settle(a);
      expect(a.downloads.tasks.map((t) => (t.gallery.key, t.status)), [('fake:s1#c1', DlStatus.done)]);
    });

    test("a series keeps the site's cover in its folder, not its first page", () async {
      final a = await fresh();
      a.sources['fake'] = CoveredSeriesSource(server.port);
      a.settings.set('dl.folder', '{title} [{id}]');
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      await settle(a);
      final home = Directory('${a.library.root()}/Series [s1]');
      expect(home.listSync().map((e) => p.basename(e.path)).toSet(), {'info.json', 'cover.png', '001 Chapter 1.cbz', '002 The middle.cbz'});
      final series = a.library.items.single;
      expect((series.isSeries, series.chapters.length), (true, 2), reason: 'the cover is not a page, so the folder stays a series');
      expect((await a.library.cover(series) as FilePage).file.path, endsWith('cover.png'));
      expect(await a.library.cover(series.chapters.first), isA<ZipPage>(), reason: 'a chapter shows its own first page');

      for (final c in [...series.chapters]) {
        await a.library.delete(c);
      }
      expect(home.existsSync(), isFalse, reason: 'the cover goes with the last chapter');
    });

    test('without saved covers a series shows its first page', () async {
      final a = await fresh();
      a.sources['fake'] = CoveredSeriesSource(server.port);
      a.settings
        ..set('dl.folder', '{title} [{id}]')
        ..set('dl.format', 'folder')
        ..set('dl.seriesCover', false);
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      await settle(a);
      final series = a.library.items.single;
      expect(series.art, isNull);
      expect((await a.library.cover(series) as FilePage).file.path, contains('001 Chapter 1'));
    });

    test('a series folder never takes another gallery\'s folder', () async {
      final a = await fresh();
      a.sources['fake'] = SeriesSource(server.port);
      a.settings.set('dl.folder', '{title}');
      final taken = Directory('${a.library.root()}/Series')..createSync(recursive: true);
      File('${taken.path}/info.json').writeAsStringSync(Gallery(source: 'fake', id: 'other', title: 'Series', pages: 1).encode());
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      await settle(a);
      expect(a.downloads.tasks.map((t) => t.status).toSet(), {DlStatus.failed});
      expect(a.downloads.tasks.first.error, contains('{id}'));
    });

    test('cancel all empties the queue and keeps what finished', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.add(Gallery(source: 'fake', id: 'done', title: 'Done', pages: 1));
      await settle(a);
      a.downloads.setPaused(true);
      for (var i = 0; i < 400; i++) {
        a.downloads.add(Gallery(source: 'fake', id: '$i', title: 'G$i', pages: 5));
      }
      a.downloads.setPaused(false);
      await Future.delayed(const Duration(milliseconds: 60));
      expect(a.downloads.cancelUnfinished(), 400);
      expect(a.downloads.tasks.map((t) => t.gallery.id), ['done']);
      final before = hits;
      await Future.delayed(const Duration(milliseconds: 300));
      expect(hits - before, lessThanOrEqualTo(4), reason: 'running ones stop at the next page');
      expect(a.library.byKey.keys, ['fake:done']);
    });

    test('a chapter cancelled while the site makes it wait never makes its folder', () async {
      final a = await fresh();
      final src = HeldSeriesSource(server.port);
      a.sources['fake'] = src;
      a.settings.set('dl.folder', '{title}');
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      a.downloads.add(series.chapterOf(src.chapters.first));
      await Future.delayed(const Duration(milliseconds: 50));
      expect(a.downloads.tasks.single.status, DlStatus.running);
      expect(a.downloads.cancelUnfinished(), 1);
      src.gate.complete();
      await Future.delayed(const Duration(milliseconds: 300));
      expect(Directory('${a.library.root()}/Series').existsSync(), isFalse);
      expect(hits, 0);
    });

    test('waiting downloads go first or last, a series with its chapters, and keep that after a restart', () async {
      final a = await fresh();
      final src = a.sources['fake'] = HeldSeriesSource(server.port);
      a.settings.set('dl.galleries', 1.0);
      a.downloads.setPaused(true);
      Gallery one(String id) => Gallery(source: 'fake', id: id, title: id, pages: 1);
      for (final id in ['a', 'b', 'c']) {
        a.downloads.add(one(id));
      }
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      List<String> order(Downloads d) => [for (final t in d.tasks) t.gallery.chapter.isEmpty ? t.gallery.id : t.gallery.chapter];
      DlTask task(String id) => a.downloads.tasks.singleWhere((t) => t.gallery.id == id);

      await a.flush();
      a.downloads.move([task('s1'), task('b')], first: true);
      expect(order(a.downloads), ['b', 's1', 'a', 'c'], reason: 'moved together they keep their order');
      a.downloads.move([task('b')], first: false);
      expect(order(a.downloads), ['s1', 'a', 'c', 'b']);
      await a.flush();
      final next = Downloads(a.net, a.settings, a.library, {}, JsonFile(a.downloads.file!.file.path))..paused = true;
      await next.load();
      expect(order(next), ['s1', 'a', 'c', 'b']);

      a.downloads.setPaused(false);
      await Future.delayed(const Duration(milliseconds: 50));
      a.downloads.move([task('c')], first: true);
      expect(order(a.downloads), ['s1', 'c', 'a', 'b'], reason: 'the running one stays on top');
      a.downloads.move([task('s1')], first: false);
      expect(order(a.downloads), ['s1', 'c', 'a', 'b'], reason: 'it no longer waits');
      a.settings.set('dl.galleries', 0.0);
      src.gate.complete();
      await Future.delayed(const Duration(milliseconds: 100));
      expect(order(a.downloads), ['c1', 'c2', 'c', 'a', 'b']);
      a.downloads.cancelUnfinished();
      await a.flush();
    });

    test('downloads Hon adds by itself wait for Wi-Fi, and no notice keeps Hon running for them', () async {
      final a = await fresh(), shown = <String?>[];
      a.sources['fake'] = FakeSource(server.port);
      final keep = KeepRunning(a.downloads, a.settings, shown.add);
      addTearDown(keep.dispose);
      Gallery one(String id) => Gallery(source: 'fake', id: id, title: id, pages: 1);
      DlTask task(String id) => a.downloads.tasks.singleWhere((t) => t.gallery.id == id);
      Future<void> done(List<String> ids) async {
        for (var i = 0; i < 200 && !ids.every((id) => task(id).status == DlStatus.done); i++) {
          await Future.delayed(const Duration(milliseconds: 20));
        }
        expect({for (final id in ids) id: task(id).status}, {for (final id in ids) id: DlStatus.done});
      }

      a.downloads.metered = true;
      for (final id in ['a', 'b', 'c']) {
        expect(a.downloads.add(one(id), auto: true), isTrue);
      }
      await Future.delayed(const Duration(milliseconds: 50));
      expect(hits, 0);
      expect([for (final t in a.downloads.tasks) a.downloads.waitsForWifi(t)], [true, true, true]);
      expect(shown, isEmpty);

      a.downloads.add(one('mine'));
      await done(['mine']);
      a.downloads.now(task('a'));
      expect(a.downloads.add(one('b')), isTrue, reason: 'asked for, it no longer waits');
      await done(['a', 'b']);
      expect([task('c').status, a.downloads.waitsForWifi(task('c')), hits], [DlStatus.queued, true, 3]);
      a.downloads.metered = false;
      await done(['c']);

      a.downloads.metered = true;
      a.downloads.add(one('d'), auto: true);
      await Future.delayed(const Duration(milliseconds: 50));
      expect(hits, 4);
      a.settings.set('dl.autoMetered', true);
      await done(['d']);
      await a.flush();
    });

    test('one going when Wi-Fi is lost waits, and goes on from the pages it has', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.pagesAtOnce = 1;
      final gate = pageGate = Completer<void>();
      a.downloads.add(Gallery(source: 'fake', id: 'auto', title: 'Auto', pages: 3), auto: true);
      final t = a.downloads.tasks.single;
      for (var i = 0; i < 200 && hits < 2; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(t.done, 1);
      a.downloads.metered = true;
      gate.complete();
      await Future.delayed(const Duration(milliseconds: 200));
      expect((t.status, a.downloads.waitsForWifi(t), hits), (DlStatus.queued, true, 2));
      a.downloads.metered = false;
      await settle(a);
      expect(t.status, DlStatus.done);
      expect(hits, lessThanOrEqualTo(4), reason: 'only the page under way may be asked for again');
    });

    test('one going when the system stops Hon waits, writes nothing, and goes on from the pages it has once let', () async {
      final a = await fresh();
      final keep = KeepRunning(a.downloads, a.settings, (_) {});
      addTearDown(keep.dispose);
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.pagesAtOnce = 1;
      final gate = pageGate = Completer<void>();
      a.downloads.add(Gallery(source: 'fake', id: 'long', title: 'Long', pages: 3));
      final t = a.downloads.tasks.single;
      for (var i = 0; i < 200 && hits < 2; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(t.done, 1);
      keep.ended(inFront: false);
      gate.complete();
      await Future.delayed(const Duration(milliseconds: 200));
      expect((t.status, t.error, hits), (DlStatus.queued, '', 2));
      expect(a.library.items, isEmpty);
      keep.started();
      await settle(a);
      expect(t.status, DlStatus.done);
      expect(hits, lessThanOrEqualTo(4), reason: 'only the page under way may be asked for again');
    });

    test('new chapters a category downloads count as added by Hon', () async {
      final a = await fresh();
      a.downloads.setPaused(true);
      final src = SeriesSource(server.port);
      a.sources['fake'] = src;
      final s = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      a.shelf.add(s);
      a.shelf.all.autoDownload = true;
      src.chapters.add(const Chapter(id: 'c3', title: '', number: 3, pages: 1));
      expect(await a.checkUpdates(), 1);
      await Future.delayed(const Duration(milliseconds: 50));
      expect([for (final t in a.downloads.tasks) (t.gallery.chapter, t.auto)], [('c3', true)]);
      await a.flush();
    });

    test("a title's own choice of automatic downloads comes before its category's", () async {
      final a = await fresh();
      a.downloads.setPaused(true);
      final src = SeriesSource(server.port);
      a.sources['fake'] = src;
      final s = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      a.shelf.add(s);
      Future<List<String>> after(String id, int number, {required bool category, required String? own}) async {
        a.shelf.all.autoDownload = category;
        a.settings.pickDownloads(s.seriesKey, own);
        src.chapters.add(Chapter(id: id, title: '', number: number.toDouble(), pages: 1));
        expect(await a.checkUpdates(), 1);
        await Future.delayed(const Duration(milliseconds: 50));
        return [for (final t in a.downloads.tasks) t.gallery.chapter];
      }

      expect(await after('c3', 3, category: true, own: 'never'), isEmpty);
      expect(await after('c4', 4, category: false, own: 'always'), ['c4']);
      expect(await after('c5', 5, category: false, own: null), ['c4']);
      await a.flush();
    });

    test('a series cancelled while the site makes it wait queues none of its chapters', () async {
      final a = await fresh();
      final src = HeldSeriesSource(server.port);
      a.sources['fake'] = src;
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      await Future.delayed(const Duration(milliseconds: 50));
      expect(a.downloads.tasks.single.status, DlStatus.running);
      expect(a.downloads.cancelUnfinished(), 1);
      src.gate.complete();
      await Future.delayed(const Duration(milliseconds: 300));
      expect(a.downloads.tasks, isEmpty);
      expect(hits, 0);
    });

    test('a chapter cancelled while its series cover is fetched never reaches the library', () async {
      final a = await fresh();
      a.sources['fake'] = CoveredSeriesSource(server.port);
      a.settings
        ..set('dl.folder', '{title}')
        ..set('dl.format', 'cbz');
      final gate = coverGate = Completer<void>();
      final series = await a.sources['fake']!.detail(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      a.downloads.add(series.chapterOf(series.chapters.first));
      for (var i = 0; i < 200 && covers == 0; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(covers, 1, reason: 'the pages are in and the cover is on its way');
      a.downloads.cancelUnfinished();
      final home = Directory('${a.library.root()}/Series');
      if (home.existsSync()) home.deleteSync(recursive: true);
      gate.complete();
      await Future.delayed(const Duration(milliseconds: 300));
      expect(home.existsSync(), isFalse);
      expect(a.library.items, isEmpty);
    });

    test('a series cover is fetched once, not again for each chapter', () async {
      final a = await fresh();
      a.sources['fake'] = CoveredSeriesSource(server.port);
      a.settings
        ..set('dl.folder', '{title}')
        ..set('dl.galleries', 1.0);
      a.downloads.add(Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series'));
      await settle(a);
      expect(a.downloads.tasks.map((t) => t.status).toSet(), {DlStatus.done});
      expect(covers, 1);
    });

    test('a finished download reads only its own folder, not the whole library', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings.set('dl.folder', '{title}');
      final other = Directory('${a.library.root()}/Other')..createSync(recursive: true);
      File('${other.path}/001.png').writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
      a.downloads.add(Gallery(source: 'fake', id: '1', title: 'New', pages: 2));
      await settle(a);
      expect(a.library.items.map((i) => i.gallery.title), ['New']);
      await a.library.scan();
      expect(a.library.items.map((i) => i.gallery.title).toSet(), {'New', 'Other'});
    });

    test('Hon asks to keep running while downloads are left, and stops asking when they end', () async {
      final a = await fresh();
      final src = HeldSeriesSource(server.port);
      a.sources['fake'] = src;
      final shown = <String?>[];
      final keep = KeepRunning(a.downloads, a.settings, shown.add);
      addTearDown(keep.dispose);
      expect(shown, isEmpty, reason: 'nothing to download, nothing asked');
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      for (final c in src.chapters) {
        a.downloads.add(series.chapterOf(c));
      }
      expect(shown.last, '2 downloads left');
      a.downloads.setPaused(true);
      expect(shown.last, isNull);
      a.downloads.setPaused(false);
      a.settings.set('dl.background', false);
      expect(shown.last, isNull);
      a.settings.set('dl.background', true);
      expect(shown.last, '2 downloads left');
      src.gate.complete();
      await settle(a);
      expect(a.downloads.tasks.map((t) => t.status).toSet(), {DlStatus.done});
      expect(shown.last, isNull);
      otherWork.value = 'Checking 1 of 2';
      addTearDown(() => otherWork.value = null);
      expect(shown.last, 'Checking 1 of 2', reason: 'a checkup keeps Hon running too');
      otherWork.value = null;
      expect(shown.last, isNull);
    });

    test('a queue left from the last run asks to keep running as soon as it is read', () async {
      final a = await fresh(), src = HeldSeriesSource(server.port);
      a.sources['fake'] = src;
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      a.downloads.add(series.chapterOf(src.chapters.first));
      await a.flush();
      final next = Downloads(a.net, a.settings, a.library, {'fake': src}, JsonFile(a.downloads.file!.file.path)), shown = <String?>[];
      final keep = KeepRunning(next, a.settings, shown.add);
      addTearDown(keep.dispose);
      await next.load();
      expect(shown, ['1 download left']);
      src.gate.complete();
      await settle(a);
    });

    test('it asks again in front, and every ten minutes while pages come', () async {
      final a = await fresh();
      final src = HeldSeriesSource(server.port);
      a.sources['fake'] = src;
      final shown = <String?>[];
      var now = DateTime(2026);
      final keep = KeepRunning(a.downloads, a.settings, shown.add, clock: () => now);
      addTearDown(keep.dispose);
      keep.again();
      expect(shown, isEmpty);
      final series = Gallery(source: 'fake', id: 's1', title: 'Series', kind: 'series', chapters: [...src.chapters]);
      a.downloads.add(series.chapterOf(src.chapters.first));
      expect(shown, ['1 download left']);
      keep.again();
      expect(shown, ['1 download left', '1 download left']);
      now = now.add(const Duration(minutes: 11));
      src.gate.complete();
      await settle(a);
      expect(shown, ['1 download left', '1 download left', '1 download left', null]);
    });

    testWidgets('pages the reader asked for are not fetched once it closes', (t) async {
      await t.runAsync(() async => app = await fresh(persist: false));
      final src = GatedPages(server.port);
      app.sources['fake'] = src;
      app.settings.set('theme.motion', 'off');
      await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'fake', id: '1', title: 'G', pages: 5))));
      for (var i = 0; i < 20 && src.asked.isEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      expect(src.asked, isNotEmpty, reason: 'the page and those after it are on their way');
      await t.pumpWidget(const SizedBox());
      src.gate.complete();
      for (var i = 0; i < 15; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      expect(hits, 0);
    });

    testWidgets('a chapter whose cached first page came from another page fetches it again', (t) async {
      await t.runAsync(() async => app = await fresh(persist: false));
      final src = ListedPages(server.port);
      app.sources['fake'] = src;
      app.settings.set('theme.motion', 'off');
      final g = Gallery(source: 'fake', id: 'recheck', title: 'G', pages: 3);
      await t.runAsync(() => app.images.get('${g.key}#0', (_) async => Uri.parse('http://127.0.0.1:${server.port}/recheck/2.png')));
      await t.pumpWidget(MaterialApp(home: ReaderScreen(g)));
      for (var i = 0; i < 30 && !src.asked.contains(0); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      expect(src.asked, contains(0));
      await t.pumpWidget(const SizedBox());
    });

    test('an image nobody wants any more is not fetched, unless another caller still wants it', () async {
      final a = await fresh(persist: false);
      final gate = Completer<void>();
      Future<Uri> url(int _) async {
        await gate.future;
        return Uri.parse('http://127.0.0.1:${server.port}/p.png');
      }

      final left = Stop();
      final alone = a.images.get('alone', url, stop: left);
      final closed = a.images.get('shared', url, stop: left);
      final reopened = a.images.get('shared', url, stop: Stop());
      left.stop();
      gate.complete();
      await expectLater(alone, throwsA(isA<Stopped>()));
      expect(await reopened, isNotEmpty);
      expect(await closed, isNotEmpty);
      expect(hits, 1);
    });

    for (final fmt in ['folder', 'cbz']) {
      test('a page that arrives after cancel all is not written ($fmt)', () async {
        final a = await fresh();
        a.sources['fake'] = FakeSource(server.port);
        a.settings
          ..set('dl.folder', '{title}')
          ..set('dl.format', fmt);
        a.downloads.add(Gallery(source: 'fake', id: 'g', title: 'Slow', pages: 1));
        for (var i = 0; i < 100 && hits == 0; i++) {
          await Future.delayed(const Duration(milliseconds: 2));
        }
        expect(hits, 1, reason: 'the page is on its way');
        a.downloads.cancelUnfinished();
        await Future.delayed(const Duration(milliseconds: 200));
        expect(under(a.library.root()).where((f) => f.endsWith('.png')), isEmpty);
        expect(under(a.downloads.workRoot!).where((f) => f.endsWith('.png')), isEmpty);
      });
    }

    test('a page the server keeps failing costs one request per try, then fails its chapter', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.retryWait = (_) => Duration.zero;
      a.downloads.add(Gallery(source: 'fake', id: 'broken', title: 'Broken', pages: 1));
      await settle(a);
      expect(a.downloads.tasks.single.status, DlStatus.failed);
      expect(a.downloads.tasks.single.error, contains('500'));
      expect(hits, 4);
    });

    test('pausing while a page waits to try again ends the wait, and resuming tries it at once', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.downloads.retryWait = (_) => const Duration(hours: 1);
      flaky = 1;
      a.downloads.add(Gallery(source: 'fake', id: 'flaky', title: 'Flaky', pages: 1));
      for (var i = 0; i < 200 && hits == 0; i++) {
        await Future.delayed(const Duration(milliseconds: 5));
      }
      await Future.delayed(const Duration(milliseconds: 50));
      final t = a.downloads.tasks.single;
      a.downloads
        ..pause(t)
        ..resume(t);
      await settle(a);
      expect(t.status, DlStatus.done, reason: t.error);
      expect(hits, 2);
    });

    for (final fmt in ['folder', 'cbz']) {
      test('a page that arrives after its paused download was removed is not written ($fmt)', () async {
        final a = await fresh();
        a.sources['fake'] = FakeSource(server.port);
        a.settings
          ..set('dl.folder', '{title}')
          ..set('dl.format', fmt);
        a.downloads.add(Gallery(source: 'fake', id: 'g', title: 'Slow', pages: 1));
        for (var i = 0; i < 100 && hits == 0; i++) {
          await Future.delayed(const Duration(milliseconds: 2));
        }
        expect(hits, 1, reason: 'the page is on its way');
        final t = a.downloads.tasks.single;
        a.downloads
          ..pause(t)
          ..remove(t);
        await Future.delayed(const Duration(milliseconds: 200));
        expect(under(a.library.root()).where((f) => f.endsWith('.png')), isEmpty);
        expect(under(a.downloads.workRoot!).where((f) => f.endsWith('.png')), isEmpty);
      });
    }

    test('parallel galleries all reach the library', () async {
      final a = await fresh();
      a.sources['fake'] = FakeSource(server.port);
      a.settings.set('dl.galleries', 8.0);
      for (var i = 0; i < 8; i++) {
        a.downloads.add(Gallery(source: 'fake', id: '$i', title: 'G', pages: 1));
      }
      await settle(a);
      expect(a.library.items.length, 8);
    });
  });

  test('spreads', () {
    expect(buildSpreads(5, two: true, coverAlone: true), [[0], [1, 2], [3, 4]]);
    expect(buildSpreads(4, two: true, coverAlone: false), [[0, 1], [2, 3]]);
    expect(buildSpreads(0, two: true, coverAlone: true), isEmpty);
  });

  for (final size in const [Size(400, 800), Size(1280, 800)]) {
    testWidgets('every section opens at ${size.width.toInt()}px, in every layout', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async => app = await fresh(persist: false));
      app.settings.tabs = [];
      app.settings.set('theme.motion', 'off');
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      for (final n in sections.keys) {
        app.settings.nav = [n, ...sections.keys.where((k) => k != n)];
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(const ReaderApp());
        await t.pump();
        expect(t.takeException(), isNull, reason: n);
      }
      for (final l in ['overlay', 'bare', 'list', 'cover']) {
        app.settings.set('grid.layout', l);
        await t.pump();
        expect(t.takeException(), isNull, reason: l);
      }
      await t.pumpWidget(const SizedBox());
      });
  }

  for (final size in const [Size(1400, 860), Size(940, 1040), Size(640, 700)]) {
    testWidgets('desktop: every section and settings page at ${size.width.toInt()}px', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async => app = await fresh(persist: false));
      app.settings
        ..set('ui.layout', 'desktop')
        ..rules = [BlRule(pattern: 'a'), BlRule(pattern: '(', match: BlMatch.regex, list: 'L')]
        ..saved = [FeedTab('Saved one', 'gone', SearchQuery(text: 'x'))]
        ..nav = [...sections.keys];
      app.settings.tabs = [];
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      for (final n in sections.keys) {
        nav.go(n);
        await t.pump();
        expect(t.takeException(), isNull, reason: n);
      }
      for (final n in ['feeds', 'search']) {
        nav.go(n);
        await t.pump();
        expect(find.textContaining('No source'), findsWidgets, reason: n);
      }
      nav.go('home');
      await t.pump();
      expect(find.text('Trending this week'), findsWidgets, reason: 'the catalogue needs no source');
      for (final c in ['Privacy', 'Appearance', 'Cover grid', 'Reader', 'Navigation', 'Feeds', 'Shortcuts', 'Extensions', 'Search', 'Filter behavior', 'Downloads', 'Network', 'Backup and reset', 'About']) {
        openSettings(c);
        await t.pump();
        expect(t.takeException(), isNull, reason: c);
      }
      openSettings('Appearance');
      app.settings.set('theme.mode', 'light');
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('desktop: shortcuts, persistent sidebar, back, context menu', (t) async {
    t.view.physicalSize = const Size(1400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async => app = await fresh(persist: false));
    app.settings
      ..set('ui.layout', 'desktop')
      ..nav = ['library', 'blacklist', 'settings', 'search'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Future<void> chord(List<LogicalKeyboardKey> mods, LogicalKeyboardKey k) async {
      for (final m in mods) {
        await t.sendKeyDownEvent(m);
      }
      await t.sendKeyEvent(k);
      for (final m in mods) {
        await t.sendKeyUpEvent(m);
      }
      await t.pumpAndSettle();
    }

    await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.digit2);
    expect(nav.current, 'blacklist');
    await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.comma);
    expect(nav.current, 'settings');
    await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.digit1);

    // Opening a gallery keeps the sidebar; Alt+Left goes back.
    nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => DetailScreen(Gallery(source: 'local', id: 'x', title: 'Opened', pages: 3, tags: [Tag.parse('tag:glasses')]))));
    await t.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(DetailScreen), findsOneWidget);

    // Right-click a tag, add it to the blacklist, undo.
    await t.tap(find.text('glasses'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Blur'));
    await t.pumpAndSettle();
    expect(app.settings.rules.single.action, BlAction.blur);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(app.settings.rules, isEmpty);

    await chord([LogicalKeyboardKey.altLeft], LogicalKeyboardKey.arrowLeft);
    expect(find.byType(DetailScreen), findsNothing);

    // Ctrl+B collapses; typing in a field does not trigger plain shortcuts.
    await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyB);
    expect(app.settings.s('side.mode'), 'icons');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a feed only loads what is near the viewport', (t) async {
    t.view.physicalSize = const Size(1400, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async => app = await fresh(persist: false));
    app.settings.set('ui.layout', 'desktop');
    final loads = <String?>[];
    Future<ResultPage> load(String? c) async {
      loads.add(c);
      await Future.delayed(const Duration(milliseconds: 100));
      final n = int.parse(c ?? '1');
      return ResultPage([
        for (var i = 0; i < 25; i++) Gallery(source: 'fake', id: '$n-$i', title: 'G $n-$i', pages: 5),
      ], next: '${n + 1}');
    }

    app.sources['fake'] = ListSource(load);
    app.settings
      ..set('theme.motion', true)
      ..tabs = [FeedTab('A', 'fake', SearchQuery()), FeedTab('B', 'fake', SearchQuery(text: 'b'))];
    nav.homeTab.value = 0;
    nav.go('home');
    await t.pumpWidget(const ReaderApp());
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(loads.length, lessThanOrEqualTo(3), reason: '$loads');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('desktop reader: clicks act at once, exit leaves no dead frame', (t) async {
    t.view.physicalSize = const Size(1400, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async => app = await fresh(persist: false));
    app.settings
      ..set('ui.layout', 'desktop')
      ..nav = ['library', 'blacklist', 'settings', 'search'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Navigator.of(t.element(find.byType(Sidebar)), rootNavigator: true).push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(Gallery(source: 'none', id: '1', title: 'Reading', pages: 4), pages: [for (var i = 0; i < 4; i++) FilePage(File('/nonexistent/$i.png'))])));
    await t.pump();
    await t.pump();
    // One frame, not a 300 ms double-tap wait.
    await t.tapAt(const Offset(700, 440));
    await t.pump();
    expect(find.text('Reading'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(700, 440));
    await t.pump();
    expect(find.text('Reading'), findsNothing);
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(700, 440));
    await t.pump();
    await t.tap(find.byType(BackButton));
    await t.pump();
    await t.pump();
    expect(find.byType(ReaderScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('filters apply on their own; the last source searched is kept', (t) async {
    t.view.physicalSize = const Size(1400, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async => app = await fresh(persist: false));
    final asked = <SearchQuery>[];
    app.sources['first'] = QuerySource([], id: 'first', name: 'First');
    app.sources['test'] = QuerySource(asked);
    app.settings
      ..set('ui.layout', 'desktop')
      ..nav = ['search', 'library', 'settings', 'blacklist'];
    nav.go('search');
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    expect(newSearch('x').source, allSources, reason: 'nothing searched yet');
    // One menu for the sources, however many there are.
    await t.tap(find.byTooltip('Site'));
    await t.pumpAndSettle();
    await t.tap(find.text('Test').last);
    await t.pumpAndSettle();
    expect(find.text('Test'), findsOneWidget, reason: 'the menu shows the source picked');
    expect(find.byType(QueryForm), findsNothing);
    await t.tap(find.byTooltip('Filters').hitTestable());
    await t.pumpAndSettle();
    final form = find.byType(QueryForm);
    await t.enterText(find.descendant(of: form, matching: find.widgetWithText(TextFormField, 'From')), '25');
    expect(asked, isEmpty);
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(asked.single.minPages, 25);
    expect(newSearch('x').source, 'test');
    await t.tap(find.widgetWithText(ChoiceChip, 'Top rated'));
    await t.pump(const Duration(seconds: 1));
    expect(asked.last.sort, 'top');
    expect(describe(FeedTab('', 'test', asked.last)), contains('Top rated'));
    for (final (finder, label) in [
      (find.widgetWithText(ChoiceChip, '4 stars'), 'stars'),
      (find.widgetWithText(FilterChip, 'Misc'), 'cats'),
      (find.descendant(of: find.ancestor(of: find.text('Removed ones'), matching: find.byType(Row)).first, matching: find.byType(Switch)), 'gone'),
    ]) {
      await t.ensureVisible(finder);
      await t.pump();
      await t.tap(finder, warnIfMissed: false);
      await t.pump(const Duration(seconds: 1));
      expect(asked.last.filters.containsKey(label), isTrue, reason: label);
    }
    expect(asked.last.filters, {'stars': '4', 'cats': ['manga'], 'gone': true});
    expect(describe(FeedTab('', 'test', asked.last)), allOf(contains('Minimum rating: 4 stars'), contains('Categories: Manga'), contains('Removed ones')));
    app.settings.set('search.auto', false);
    await t.enterText(find.descendant(of: form, matching: find.widgetWithText(TextFormField, '25')), '50');
    await t.pump(const Duration(seconds: 2));
    expect(asked.length, 5, reason: "no search while auto is off");
    lastSource = null;
    expect(newSearch('x').source, allSources);
    app.sources.remove('first');
    expect(newSearch('x').source, 'test', reason: 'the only one');
    await t.pumpWidget(const SizedBox());
  });

  for (final (name, size, layout, style) in const [
    ('desktop', Size(640, 700), 'desktop', 'auto'),
    ('phone', Size(390, 844), 'touch', 'material'),
    ('iPhone', Size(390, 844), 'touch', 'ios'),
    ('tablet', Size(1024, 768), 'touch', 'auto'),
  ]) {
    testWidgets('source filters in the tab editor: $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() async => app = await fresh(persist: false));
      app.sources['test'] = QuerySource([]);
      app.settings
        ..set('ui.layout', layout)
        ..set('ui.style', style);
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      final tab = FeedTab('Mine', 'test', SearchQuery());
      final done = editQuery(t.element(find.byType(Scaffold).first), tab, withName: true);
      await t.pumpAndSettle();
      for (final s in ['Minimum rating', 'Categories', 'Removed ones']) {
        await t.ensureVisible(find.text(s));
        await t.pump();
      }
      await t.tap(find.widgetWithText(ChoiceChip, '4 stars'));
      await t.pump();
      for (final c in ['Manga', 'Misc']) {
        final chip = find.widgetWithText(FilterChip, c);
        await t.ensureVisible(chip);
        await t.pump();
        final before = t.getRect(chip);
        await t.tap(chip);
        await t.pumpAndSettle();
        expect(t.getRect(chip), before, reason: 'chips stay put under the pointer');
      }
      expect(t.takeException(), isNull);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      final saved = (await done)!;
      expect(saved.query.filters, {'stars': '4', 'cats': <String>[]});
      expect(describe(saved), allOf(contains('Minimum rating: 4 stars'), contains('Categories: none')));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a page missing on one site opens on its mirror', (t) async {
    await t.runAsync(() async => app = await fresh(persist: false));
    final eh = MirrorSource('eh', 'Site', ['exh', 'gone']), exh = MirrorSource('exh', 'Mirror', ['eh']);
    app.sources
      ..['eh'] = eh
      ..['exh'] = exh;
    final g = Gallery(source: 'eh', id: '7/abc', title: 'Both', pages: 3, url: 'https://site/g/7/abc');
    expect(elsewhere(g, app.sources).map((s) => s.id), ['exh'], reason: 'only installed ones');
    expect(galleryOn(g, exh).key, 'exh:7/abc');
    expect(galleryOn(g, exh).url, isEmpty);

    app.settings
      ..set('theme.motion', 'off')
      ..set('reader.double', 'never');
    await t.pumpWidget(MaterialApp(home: ReaderScreen(g, start: 1)));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump();
    expect(find.text('Page 2: Not available on Site.'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Open in Mirror'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(t.widget<ReaderScreen>(find.byType(ReaderScreen)).gallery.key, 'exh:7/abc');
    expect(t.widget<ReaderScreen>(find.byType(ReaderScreen)).start, 1, reason: 'same page');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump();
    expect(exh.asked, contains('exh:7/abc#1'));
    await t.pumpWidget(const SizedBox());
  });

  test('selection: toggle, range, all', () {
    final s = Selection()..order = ['a', 'b', 'c', 'd'];
    s.toggle('b');
    s.extendTo('d');
    expect(s.keys, {'b', 'c', 'd'});
    s.toggle('c');
    expect(s.keys, {'b', 'd'});
    s.all();
    expect(s.keys.length, 4);
    s.clear();
    expect(s.active, isFalse);
  });

  test('exports never carry proxy logins', () async {
    final a = await fresh(persist: false);
    a.settings.set('net.proxy', 'user:pw@proxy.lan:8080');
    expect(a.settings.export()['net.proxy'], 'proxy.lan:8080');
    expect(a.settings.s('net.proxy'), contains('user:pw'));
  });

  testWidgets('blacklist rule can be added and settings are searchable', (t) async {
    await t.runAsync(() async => app = await fresh(persist: false));
    app.settings
      ..set('theme.motion', 'off')
      ..nav = ['blacklist', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    expect(find.text('No rules'), findsOneWidget);
    await t.tap(find.byType(FloatingActionButton));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextFormField, 'Pattern'), 'glasses');
    await t.pump();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(app.settings.rules.single.pattern, 'glasses');
    await t.tap(find.byTooltip('Settings')); // 800x600 touch is a tablet: Settings sits at the end of the tab bar
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'pure black');
    await t.pump();
    await t.tap(find.text('Pure black background'));
    await t.pump();
    expect(app.settings.b('theme.black'), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: keys, rtl arrows, all modes', (t) async {
    late List<LocalPage> files;
    await t.runAsync(() async {
      app = await fresh(persist: false);
      final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      files = [for (var i = 0; i < 5; i++) FilePage(await File('${d.path}/$i.png').writeAsBytes(png))];
    });
    app.settings
      ..set('theme.motion', 'off')
      ..set('reader.pageNumber', true)
      ..set('reader.double', 'never'); // 800x600 touch counts as a tablet in landscape
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 5), pages: files)));
    await t.pump();
    expect(find.text('1 / 5'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(find.text('2 / 5'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pump();
    expect(find.text('5 / 5'), findsOneWidget);
    app.settings.set('reader.mode', 'rtl');
    await t.pump();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(find.text('4 / 5'), findsOneWidget);
    for (final m in ['vertical', 'webtoon', 'ltr']) {
      app.settings.set('reader.mode', m);
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull, reason: m);
    }
    for (final f in ['width', 'height', 'none', 'contain']) {
      app.settings.set('reader.fit', f);
      await t.pump();
      expect(t.takeException(), isNull, reason: f);
    }
    app.settings.set('reader.double', 'always');
    await t.pump();
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('detail and query editor build on a phone', (t) async {
    t.view.physicalSize = const Size(380, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async => app = await fresh(persist: false));
    await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'local', id: 'x', title: 'Title', pages: 3, tags: [Tag.parse('artist:a'), Tag.parse('tag:b')]))));
    await t.pump();
    expect(find.text('Read'), findsOneWidget);
    expect(t.takeException(), isNull);
    app.sources['test'] = QuerySource([]);
    for (final s in ['test', 'gone']) {
      await t.pumpWidget(MaterialApp(home: QueryEditor(FeedTab('Tab', s, SearchQuery()), withName: true)));
      await t.pump();
      expect(t.takeException(), isNull, reason: s);
    }
    await t.pumpWidget(const SizedBox());
  });
}
