import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/doubt.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/extensions/checkup.dart';
import 'package:hon/extensions/checkup_look.dart';
import 'package:hon/extensions/checkup_run.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/extensions/protocol.dart';
import 'package:hon/sources/source.dart';
import 'package:image/image.dart' as img;

/// A made-up site: 12 titles, title 1 with 200 chapters and the rest with 5, every chapter of 9
/// pages. [broken] is a way a site or an extension goes wrong without an error.
String site([String broken = '']) => '''
var broken = '$broken';
var extension = {
  manifest: {
    id: 'test.known', name: 'Known', version: '1.0.0', api: 1, fetchHosts: ['pictures.test'],
    links: [{ match: '^https://known\\\\.test/t/(\\\\d+)', id: '\$1' }],
    filters: [
      { key: 'status', type: 'select', label: 'Status', options: [{ value: 'ongoing' }, { value: 'paused' }, { value: 'finished' }] },
      { key: 'genre', type: 'multiselect', label: 'Genre', options: [{ value: 'action' }, { value: 'drama' }, { value: 'horror' }] },
      { key: 'deep', type: 'toggle', label: 'Search descriptions too' },
    ],
  },
  async search(query) {
    var ids = [];
    for (var i = 1; i <= 12; i++) ids.push(i);
    if (query.text) ids.reverse();
    // Every title is ongoing, as on a list of the latest updates.
    if (query.filters.status && query.filters.status !== 'ongoing') ids = ids.slice(9);
    if (query.filters.genre && query.filters.genre.length && broken !== 'genre') ids = ids.slice(3);
    return { items: ids.map(function (i) {
      return { id: broken === 'troll' ? '99' + i : '' + i, title: broken === 'troll' ? 'Happy New Year' : 'Story ' + i, kind: 'series', thumb: 'https://pictures.test/cover-' + i };
    }), next: null };
  },
  async item(id) {
    var n = id === '1' ? 200 : 5, ch = [];
    for (var i = 1; i <= n; i++) ch.push({ id: 'c' + i, title: '', number: i });
    if (broken === 'newest' && n > 15) ch = ch.slice(-15);
    if (broken === 'twoless' && n > 15) ch.splice(3, 2);
    if (broken === 'more') ch.push({ id: 'c' + (n + 1), title: '', number: n + 1 });
    if (broken === 'reversed') ch.reverse();
    return { id: id, title: broken === 'stranger' ? 'Something else' : 'Story ' + id, kind: 'series',
      url: 'https://known.test/t/' + id, thumb: 'https://pictures.test/cover-' + (broken === 'cover' ? '7' : '') + id, chapters: ch };
  },
  async pages(req) {
    var n = broken === 'short' ? 2 : 9, out = [];
    for (var i = 0; i < n; i++) {
      var p = broken === 'shuffled' ? (i * 2 + 1) % n : broken === 'swapped' && (i === 2 || i === 6) ? 8 - i : i;
      out.push('https://pictures.test/' + (broken === 'notice' ? 'notice' : req.id + '-' + req.chapter + '-' + p));
    }
    return out;
  },
};
''';

String siteAt(String base) => site().replaceAll('https://pictures.test', base).replaceAll("'pictures.test'", "'127.0.0.1'");

/// A picture of its own for each address, as a site's pages are.
Uint8List drawn(String name, {int width = 120, int quality = 90}) {
  final small = img.Image(width: 6, height: 9);
  var x = name.codeUnits.fold(7, (a, b) => (a * 31 + b) & 0x7fffffff);
  for (final p in small) {
    x = (x * 1103515245 + 12345) & 0x7fffffff;
    final v = (x >> 16) & 0xff;
    p.setRgb(v, v, v);
  }
  return img.encodeJpg(img.copyResize(small, width: width, interpolation: img.Interpolation.nearest), quality: quality);
}

Future<Uint8List> pictures(Uri u) async => drawn(u.path);

Future<Checkup> check(String code, {List<SeenTitle>? known, Future<Uint8List> Function(Uri) fetch = pictures}) async {
  final s = ExtensionSource(Extension(code: code, manifest: checkHonManifest(await Extension.readManifest(code)), cache: ExtensionCache()));
  addTearDown(s.ext.dispose);
  return checkSource(s, fetch: fetch, seed: 3, known: known);
}

CheckStep step(Checkup c, String name) => c.steps.firstWhere((s) => s.name == name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  /// As kept in a file between checkups.
  late List<SeenTitle> known;
  setUpAll(() async {
    final first = await check(site(), known: const []);
    expect(step(first, 'Known titles').status, CheckStatus.pass, reason: step(first, 'Known titles').detail);
    known = [for (final t in first.look!.titles) SeenTitle.parse(jsonDecode(jsonEncode(t.toJson())))!];
  });

  test('with nothing known, the title with most chapters and another are looked at', () async {
    final c = await check(site(), known: const []);
    expect((c.look!.titles.length, c.look!.titles.first.title, c.look!.titles.first.chapters), (2, 'Story 1', 200));
    expect([for (final t in c.look!.titles) [for (final p in t.pictures) p.page]], [[0, 1, 2, 3, 4, 5, 6, 7, 8], [0, 4, 8]]);
    expect(c.look!.listing.length, 12);
    expect(c.look!.listing.where((l) => l.cover != null).length, 3);
    expect(img.decodeJpg(c.look!.titles.first.pictures.first.jpeg!)!.width, 120);
    expect(jsonEncode(c.toJson()), isNot(contains('jpeg')), reason: 'a report can be posted; the pictures never');
  });

  test('a site that stays as known passes, with new chapters and pictures saved again smaller too', () async {
    final same = await check(site(), known: known);
    expect((step(same, 'Known titles').status, step(same, 'Known titles').detail), (CheckStatus.pass, '2 as known'));
    final more = await check(site('more'), known: known);
    expect(step(more, 'Known titles').status, CheckStatus.pass);
    final smaller = await check(site(), known: known, fetch: (u) async => drawn(u.path, width: 84, quality: 40));
    expect(step(smaller, 'Known titles').status, CheckStatus.pass, reason: step(smaller, 'Known titles').detail);
  });

  for (final (broken, says) in [
    ('newest', '185 of 200 chapters are gone (1–185)'),
    ('shuffled', 'other picture'),
    ('swapped', 'pages 3, 7 are other pictures'),
    ('notice', 'the same picture on pages 1, 2, 3, 4, 5, 6, 7, 8, 9'),
    ('stranger', 'the title is now “Something else”'),
    ('reversed', 'the chapters are in the opposite order'),
    ('short', '2 pages, 9 before'),
  ]) {
    test('a site gone wrong without an error fails: $broken', () async {
      final st = step(await check(site(broken), known: known), 'Known titles');
      expect(st.status, CheckStatus.fail, reason: st.detail);
    expect(st.detail, contains(says));
    });
  }

  test('a known answer with three pages gets the rest of its short chapter', () async {
    final three = [
      for (final t in known)
        SeenTitle.parse({...jsonDecode(jsonEncode(t.toJson())) as Map, 'pictures': [for (final p in t.pictures) if (p.page % 4 == 0) p.toJson()]})!,
    ];
    final c = await check(site(), known: three);
    expect(step(c, 'Known titles').status, CheckStatus.pass, reason: step(c, 'Known titles').detail);
    expect([for (final t in c.look!.titles) t.pictures.length], [9, 3]);
  });

  test('a site that asks to slow down gives up only the pages beyond the usual three', () async {
    Future<Checkup> slow(int page) => check(site(), known: known, fetch: (u) async {
          if (u.path.startsWith('/1-') && u.path.endsWith('-$page')) throw SourceException('slow down', code: 'limit');
          return pictures(u);
        });
    final spare = await slow(3);
    expect(step(spare, 'Known titles').status, CheckStatus.pass, reason: step(spare, 'Known titles').detail);
    expect([for (final p in spare.look!.titles.first.pictures) p.page], [0, 1, 2, 4, 8]);
  });

  test('a long chapter is looked at all along, within a limit', () {
    final at = SeenTitle.pagesToSee(200, closely: true);
    expect((at.length, at.first, at.last), (20, 0, 199));
    expect(SeenTitle.pagesToSee(1, closely: true), [0]);
    expect(SeenTitle.pagesToSee(0), isEmpty);
    expect(SeenTitle.pagesToSee(9), [0, 4, 8]);
  });

  for (final (broken, says) in [('twoless', '2 of 200 chapters are gone (4–5)'), ('cover', 'another cover')]) {
    test('what a site may do by itself only warns: $broken', () async {
      final st = step(await check(site(broken), known: known), 'Known titles');
      expect(st.status, CheckStatus.warn, reason: st.detail);
    expect(st.detail, contains(says));
    });
  }

  test('a notice in place of every page is found with nothing known yet', () async {
    final st = step(await check(site('notice'), known: const []), 'Known titles');
    expect(st.status, CheckStatus.fail, reason: st.detail);
    expect(st.detail, allOf(contains('the same picture on pages'), contains('have the same page')));
  });

  test('a list of one title over and over fails, and titles that open as others do', () async {
    final troll = step(await check(site('troll')), 'Listing');
    expect((troll.status, troll.detail), (CheckStatus.fail, '12 of 12 titles are called “Happy New Year”'));
    final stranger = step(await check(site('stranger')), 'Names');
    expect(stranger.status, CheckStatus.fail, reason: stranger.detail);
    expect(stranger.detail, contains('“Story 1” opens “Something else”'));
  });

  test('a filter that changes nothing whatever is picked warns; an option that fits every title does not', () async {
    final dead = step(await check(site('genre'), known: const []), 'Filters');
    expect(dead.status, CheckStatus.warn);
    expect(dead.detail, '3 tried; the list stays the same whatever is picked in Genre');
    expect(step(await check(site(), known: const []), 'Filters').status, CheckStatus.pass);
  });

  test('a request with known answers leaves what was seen beside the report, one file an extension', () async {
    final d = await Directory.systemTemp.createTemp('hon-look');
    addTearDown(() => d.delete(recursive: true));
    final hon = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => site.close(force: true));
    site.listen((r) async {
      r.response.add(drawn(r.uri.path));
      await r.response.close();
    });
    final code = siteAt('http://127.0.0.1:${site.port}');
    await File('${d.path}/known.js').writeAsString(code);
    await File('${d.path}/checkup-request.json').writeAsString(jsonEncode({
      'files': ['known.js'],
      'known': {'test.known': [for (final t in known) t.toJson()]},
    }));
    await runCheckupRequest(d, extensions: hon.extensions, net: hon.net, hon: '1.0.0');
    final seen = jsonDecode(await File('${d.path}/looks/test.known.json').readAsString()) as Map;
    expect((seen['checkup'] as Map)['status'], 'pass', reason: '${seen['checkup']}');
    expect([for (final t in seen['titles'] as List) (t as Map)['title']], ['Story 1', known.last.title]);
    expect(await File('${d.path}/checkup-report.json').readAsString(), isNot(contains('jpeg')));
  });

  test('a name cut short or listed under another of its names is the same title', () {
    expect(sameTitle('The Long Road…', 'The Long Road to the Sea'), isTrue);
    expect(sameTitle('Solo Leveling', '나 혼자만 레벨업', ['Solo Leveling']), isTrue);
    expect(sameTitle('Berserk!', 'berserk'), isTrue);
    expect(sameTitle('Berserk', 'Happy New Year'), isFalse);
  });
}
