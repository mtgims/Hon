import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/catalogue_covers.dart';
import 'package:hon/core/large_covers.dart';
import 'package:hon/core/library_item.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/work.dart';
import 'package:image/image.dart' as img;

import 'support/fake_catalogue.dart';

Uint8List picture(int width) => img.encodeJpg(img.Image(width: width, height: width * 3 ~/ 2));

void main() {
  late HttpServer server;
  late String base;
  late Directory dir;
  late App app;

  /// What the site and the catalogue's picture server have, by path; anything else is a 404.
  late Map<String, List<int>> pictures;
  late List<String> asked;
  late List<FakeTitle> titles;
  late DateTime now;

  /// What asking the catalogue throws while it's down.
  Exception? down;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon_covers');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    asked = [];
    server.listen((r) async {
      asked.add(r.uri.path);
      final bytes = pictures[r.uri.path];
      if (bytes == null) {
        r.response.statusCode = 404;
      } else {
        r.response
          ..headers.contentType = ContentType('image', 'jpeg')
          ..add(bytes);
      }
      await r.response.close();
    });
    pictures = {'/small.jpg': picture(230), '/cover/w960/1.jpg': picture(960)};
    titles = const [FakeTitle(1, 'Moonlit Garden', coverWidth: 1100)];
    now = DateTime(2026, 12, 27);
    down = null;
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  late List<String> searched;
  /// As after a start: what was kept is read from its file.
  Future<CatalogueCovers> open() async {
    searched = [];
    final catalogue = MangaBaka((uri, {jsonBody}) async {
      searched.add(uri.queryParameters['q'] ?? uri.path);
      if (down case final e?) throw e;
      return jsonBytes(uri.path == '/v1/series/search'
          ? mbSearch(titles, 1, 50, base: base)
          : {'status': 200, 'data': mbSeries(titles.first, base: base)});
    }, api: Uri.parse('https://api.example.test'), away: false);
    final c = CatalogueCovers(() => catalogue, app.images, app.shelf, app.settings, LargeCovers(app.images, app.shelf, app.sources),
        JsonFile('${dir.path}/covers.json'), now: () => now, apart: Duration.zero);
    await c.load();
    return c;
  }

  Gallery title({String name = 'Moonlit Garden', String id = '1', double last = 40, String author = 'Han Jiwoo'}) => Gallery(
      source: 'site',
      id: id,
      title: name,
      kind: 'series',
      thumb: '$base/small.jpg',
      tags: [if (author.isNotEmpty) Tag('author', author)],
      chapters: [Chapter(id: 'c', title: '', number: last)]);

  Future<void> find(CatalogueCovers c, Gallery g, {double px = 900, LibraryItem? item}) => c.find(g, item, px, stop: Stop());
  String sharp() => '$base/cover/w960/1.jpg';

  test('a small cover gets the sharper one, which is still there after a restart with the catalogue down', () async {
    var c = await open();
    var told = 0;
    c.addListener(() => told++);
    await find(c, title());
    expect(c.of(title()), sharp());
    expect(told, 1);
    await c.file.flush();

    down = NetException('down');
    pictures.remove('/cover/w960/1.jpg');
    asked.clear();
    c = await open();
    now = now.add(const Duration(days: 40));
    await find(c, title());
    expect(searched, ['Moonlit Garden'], reason: 'time to look again');
    expect(c.of(title()), sharp());
    final kept = await app.images.get(sharp(), (_) async => Uri.parse(sharp()));
    expect(kept, picture(960));
    expect(asked, isEmpty, reason: 'both pictures are on the device');
  });

  test('while the catalogue is down nothing changes, and it is left alone for a while', () async {
    down = NetException('down');
    final c = await open();
    await find(c, title());
    await find(c, title(name: 'Iron Harbor', id: '2'));
    expect(c.of(title()), isNull);
    expect(searched, hasLength(1));
    down = null;
    now = now.add(const Duration(minutes: 11));
    await find(c, title());
    expect(c.of(title()), sharp());
  });

  test('it waits as long as the catalogue asks', () async {
    down = AskedToWait('api.example.test', now.add(const Duration(hours: 1)));
    final c = await open();
    await find(c, title());
    down = null;
    now = now.add(const Duration(minutes: 50));
    await find(c, title());
    expect(searched, hasLength(1));
    now = now.add(const Duration(minutes: 11));
    await find(c, title());
    expect(c.of(title()), sharp());
  });

  for (final (what, bytes) in [
    ('a page instead of a picture', 'x<html>Down for maintenance</html>'.codeUnits),
    ('a picture cut off halfway', picture(960).sublist(0, 900)),
    ('a picture no larger than the one it has', picture(240)),
  ]) {
    test('$what is not used, nor kept for the next time', () async {
      pictures['/cover/w960/1.jpg'] = bytes;
      var c = await open();
      await find(c, title());
      expect(c.of(title()), isNull);
      pictures['/cover/w960/1.jpg'] = picture(960);
      c = await open();
      await find(c, title());
      expect(c.of(title()), sharp());
    });
  }

  test('a cover the catalogue changed takes its place once it is in; one it took away stays', () async {
    final c = await open();
    await find(c, title());
    titles = const [FakeTitle(7, 'Moonlit Garden', coverWidth: 1100)];
    now = now.add(const Duration(days: 31));
    await find(c, title());
    expect(c.of(title()), sharp(), reason: 'the new picture is not to be had');

    pictures['/cover/w960/7.jpg'] = picture(960);
    final after = await open();
    await find(after, title());
    expect(after.of(title()), '$base/cover/w960/7.jpg');
    titles = const [];
    now = now.add(const Duration(days: 31));
    await find(after, title());
    expect(after.of(title()), '$base/cover/w960/7.jpg');
  });

  test('only a large cover too small for its place is looked up', () async {
    final c = await open();
    await find(c, title(), px: 250);
    pictures['/small.jpg'] = picture(230);
    await find(c, title()..cover = '$base/large.jpg', px: 280);
    expect(searched, isEmpty);
  });

  test('a cover the user put there, and a title of their own, are never looked up', () async {
    final c = await open(), art = File('${dir.path}/cover.jpg')..writeAsBytesSync(picture(200));
    await find(c, title(), item: LibraryItem(title(), dir.path, now, art: art));
    await find(c, title(), item: LibraryItem(title(), dir.path, now));
    await find(c, Gallery(source: 'local', id: 'mine', title: 'Moonlit Garden', kind: 'series'));
    expect(searched, isEmpty);
    art
      ..writeAsBytesSync(pictures['/small.jpg']!)
      ..setLastModifiedSync(DateTime(2026, 2));
    await find(c, title(), item: LibraryItem(title(), dir.path, now, art: art));
    expect(c.of(title()), sharp());
  });

  test('Only the source asks nothing and shows nothing, and so does turning the catalogue off', () async {
    final c = await open();
    await find(c, title());
    for (final (key, off, on) in [('detail.largePicture', 'source', 'sharpest'), ('catalogue.on', false, true)]) {
      app.settings.set(key, off);
      await find(c, title(name: 'Iron Harbor', id: '2'));
      expect(c.of(title()), isNull);
      app.settings.set(key, on);
      expect(c.of(title()), sharp());
    }
    expect(searched, ['Moonlit Garden']);
  });

  test('covers of titles in the library are the ones to keep', () async {
    final c = await open();
    await find(c, title());
    expect(c.inLibrary, isEmpty);
    app.shelf.add(title());
    expect(c.inLibrary, [sharp()]);
  });

  group('which title it is', () {
    CatalogueTitle? pick(Gallery g, double last, List<FakeTitle> found) =>
        CatalogueCovers.sameTitle(g, last, [for (final t in found) CatalogueTitle.fromMangaBaka(mbSeries(t))!]);
    const series = FakeTitle(1, 'BLAME!', chapters: '66', authors: ['Tsutomu Nihei']),
        pilot = FakeTitle(2, 'BLAME', chapters: '1', authors: ['Tsutomu Nihei']);

    test('a series is told from its pilot by the same author', () {
      final g = title(name: 'Blame!', author: 'nihei tsutomu');
      expect(pick(g, 67, [pilot, series])?.id, 1);
      expect(pick(g, 0, [pilot, series]), isNull, reason: "it can't tell");
    });

    test("another author's title of the same name is not it", () {
      final g = title(name: 'Hero Killer', author: 'Kkulbeol');
      const other = FakeTitle(3, 'Hero Killer', chapters: '1', authors: ['Daiki Kase']);
      expect(pick(g, 304, [other]), isNull);
      expect(pick(g, 304, [other, const FakeTitle(4, 'Hero Killer', chapters: '304', authors: ['Kkulbeol'])])?.id, 4);
    });

    test('a title of another name is not it', () => expect(pick(title(name: 'Blame! Academy'), 10, [series]), isNull));
  });
}
