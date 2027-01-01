// A made-up manga site for the integration and end-to-end tests: a JSON API, page images drawn
// on request, and an unsigned repo serving a Hon extension for it. It listens on 127.0.0.1 only,
// so it works the same on the PC, in CI and inside an Android emulator, and nothing in it is
// anyone's work.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:extension_engine/ed25519.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/net.dart';
import 'package:image/image.dart' as img;

import 'fake_catalogue.dart';

class FakeSeries {
  final String id, title;
  final List<String> tags;
  final int chapters, pages;
  const FakeSeries(this.id, this.title, this.tags, {required this.chapters, required this.pages});
}

class FakeSite {
  static const extensionId = 'test.fakesite';
  static const extensionName = 'Fake Site';

  static const catalogue = [
    FakeSeries('1', 'Moonlit Garden', ['genre:romance', 'genre:drama'], chapters: 3, pages: 4),
    FakeSeries('2', 'Iron Harbor', ['genre:action'], chapters: 2, pages: 3),
    FakeSeries('3', 'Paper Lanterns', ['genre:horror'], chapters: 1, pages: 2),
  ];

  /// The same series as the catalogue knows them, MangaBaka's ids from 101, MangaUpdates' from
  /// 5001; newest release first.
  static const titles = [
    FakeTitle(101, 'Moonlit Garden', genres: ['romance', 'drama'], mu: 5001, other: {'ko': '달빛 정원'}),
    FakeTitle(102, 'Iron Harbor', genres: ['action'], type: 'manga', mu: 5002),
    FakeTitle(103, 'Paper Lanterns', genres: ['horror'], type: 'manhua', mu: 5003),
  ];

  /// MangaBaka on this site, for [App.testCatalogue].
  MangaBaka catalogueFor(Net net, {DayCache? cache}) =>
      MangaBaka(netFetch(net), cache: cache, api: base.resolve('/mb'), releasesApi: base.resolve('/mu'));

  final HttpServer _server;
  final Uri base;

  /// Every path asked for, in order.
  final hits = <String>[];

  /// Paths starting with a key answer with its status instead, until removed.
  final failing = <String, int>{};

  /// Paths starting with a key answer 429 and a Retry-After of as many seconds, until removed.
  final busy = <String, int>{};

  /// Paths starting with one of these get what Cloudflare answers a network its site refuses.
  final refusing = <String>{};
  static const refusal = '<!DOCTYPE html><html><head><title>Attention Required! | Cloudflare</title></head><body>'
      '<div id="cf-error-details"><h1 data-translate="block_headline">Sorry, you have been blocked</h1></div></body></html>';

  /// Whether the site's answers want a check passed first, as Cloudflare asks: a [pass] cookie.
  bool guarded = false;
  static const pass = 'let-in';

  /// Whether whoever is shown the check passes it.
  bool passable = true;

  /// While set, page images wait for it before answering.
  Completer<void>? holdPages;

  /// While set, page images go out one by one, this long apart.
  Duration? pace;
  Future<void> _paced = Future.value();

  /// The extension's version, in the repo and in its code.
  String version = '1.0.0';

  /// Whether the extension says its site is for adults only.
  bool adult = false;

  /// Whether the extension has a password setting, and a plain one beside it.
  bool signsIn = false;

  /// Whether a page asked for without the site's Referer is sent on to a [notice], and whether the
  /// extension gives its pages that Referer.
  bool guardsPages = false, sendsReferer = false;
  static const notice = 'notice';

  /// A chapter the extension says needs an account, by id, though its site has no sign-in.
  String? locked;

  /// The key the repo is signed with; null: unsigned.
  List<int>? signer;

  /// How many more times each page is sent only by half, as from a server whose own copy broke off.
  final cut = <String, int>{};

  /// Ends each chapter's id: a new one lists the same chapters under new addresses.
  String idEnd = '';

  /// Series the site names otherwise now, by id.
  final renamed = <String, String>{};

  /// Chapters listed after the series' own.
  int more = 0;

  /// Other uploads of the series' own chapters: ends of their ids, each with its language and group.
  final uploads = <String, ({String language, String group})>{};

  final _images = <String, Uint8List>{};

  FakeSite._(this._server) : base = Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<FakeSite> start() async {
    final site = FakeSite._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    site._server.listen(site._answer);
    return site;
  }

  Future<void> close() => _server.close(force: true);

  /// The repo to add in Hon: the folder holding index.json.
  String get repoUrl => '$base/repo/';

  FakeSeries series(String id) => catalogue.firstWhere((s) => s.id == id);

  /// The bytes last sent for an image: `<series>/<chapter>/<page>`, or `cover-<series>`.
  List<int>? served(String key) => _images[key];

  String get extensionCode => '''
var BASE = '$base';
function toItem(s) {
  return { id: s.id, title: s.title, kind: 'series', tags: s.tags, url: BASE + '/series/' + s.id,
    thumb: BASE + '/img/' + s.id + '/cover.png', cover: BASE + '/img/' + s.id + '/large.png', description: s.description };
}
async function api(path, query) {
  var r = await host.fetch(BASE + '/api/' + path, { query: query });
  if (r.status === 404) throw host.error('notFound', 'Not on Fake Site');
  if (r.status === 429) throw host.error('limit', 'Fake Site asks to slow down');
  if (!r.ok) throw host.error('site', 'Fake Site answered ' + r.status);
  return r.json();
}
var extension = {
  manifest: { id: '$extensionId', name: '$extensionName', version: '$version', api: 1, languages: ['en'],${adult ? ' adult: true,' : ''}${signsIn ? " hosts: ['127.0.0.1'], settings: [{ key: 'pass', type: 'password', label: 'Password' }, { key: 'size', type: 'text', label: 'Size', default: '' }]," : ''}
    fetchHosts: ['127.0.0.1'],
    links: [{ match: '^https?://127\\\\.0\\\\.0\\\\.1(?::[0-9]+)?/series/([^/?#]+)', id: '\$1' }] },
  async search(query, cursor) {
    var j = await api('search', { q: query.text, page: String(cursor || 1) });
    return { items: j.results.map(toItem), next: j.more ? (cursor || 1) + 1 : null };
  },
  async item(id) {
    var s = await api('series', { id: id });
    var item = toItem(s);
    item.chapters = s.chapters.map(function (c) { return { id: c.id, title: c.title, number: c.number, pages: c.pages, language: c.language, groups: c.groups }; });
    return item;
  },
  async page(req) {${locked == null ? '' : "\n    if (req.chapter === '$locked') throw host.error('login', 'Fake Site keeps this chapter locked');"}
    var url = BASE + '/img/' + req.id + '/' + req.chapter + '/' + (req.index + 1) + '.png';
    return ${sendsReferer ? "{ url: url, headers: { Referer: BASE + '/' } }" : 'url'};
  },
};
''';

  Map<String, Object?> get _index => {
        if (signer case final key?) 'keys': [base64.encode(ed25519PublicKey(key))],
        'extensions': [
          {
            'id': extensionId,
            'name': extensionName,
            'version': version,
            if (adult) 'adult': true,
            'description': 'Made-up series for tests',
            'url': 'fakesite.js',
            'sha256': sha256.convert(utf8.encode(extensionCode)).toString(),
          }
        ],
      };

  Future<void> _answer(HttpRequest r) async {
    final path = r.uri.path;
    hits.add(path);
    final res = r.response;
    try {
      for (final MapEntry(:key, :value) in failing.entries) {
        if (path.startsWith(key)) {
          res.statusCode = value;
          return;
        }
      }
      for (final MapEntry(:key, :value) in busy.entries) {
        if (path.startsWith(key)) {
          res.statusCode = 429;
          res.headers.set('retry-after', '$value');
          return;
        }
      }
      if (refusing.any(path.startsWith)) {
        res.statusCode = 403;
        res.headers.contentType = ContentType.html;
        res.write(refusal);
        return;
      }
      if (guarded && path.startsWith('/api/') && !r.cookies.any((c) => c.name == 'cf_clearance' && c.value == pass)) {
        res.statusCode = 403;
        res.headers.set('cf-mitigated', 'challenge');
        res.headers.contentType = ContentType.html;
        res.write('<!DOCTYPE html><title>Just a moment...</title>');
        return;
      }
      switch (path.split('/').where((s) => s.isNotEmpty).toList()) {
        case ['repo', 'index.json']:
          _json(res, _index);
        case ['repo', 'index.json.sig'] when signer != null:
          res.write(base64.encode(ed25519Sign(signer!, utf8.encode(jsonEncode(_index)))));
        case ['repo', 'fakesite.js']:
          res.headers.contentType = ContentType('application', 'javascript', charset: 'utf-8');
          res.write(extensionCode);
        case ['api', 'search']:
          final q = (r.uri.queryParameters['q'] ?? '').toLowerCase();
          _json(res, {
            'results': [for (final s in catalogue) if (s.title.toLowerCase().contains(q)) _series(s)],
            'more': false,
          });
        case ['api', 'series']:
          final s = catalogue.where((s) => s.id == r.uri.queryParameters['id']).firstOrNull;
          if (s == null) {
            res.statusCode = 404;
            return;
          }
          _json(res, {
            ..._series(s),
            'chapters': [
              for (var c = 1; c <= s.chapters + more; c++) {'id': 'c$c$idEnd', 'title': 'Chapter $c', 'number': c, 'pages': s.pages, 'language': 'en'},
              for (final MapEntry(:key, value: u) in uploads.entries)
                for (var c = 1; c <= s.chapters; c++)
                  {'id': 'c$c$key', 'title': 'Chapter $c', 'number': c, 'pages': s.pages, 'language': u.language, 'groups': [u.group]},
            ],
          });
        case ['mb', 'v1', 'series', 'search']:
          final q = r.uri.queryParameters;
          final types = r.uri.queryParametersAll['type'] ?? const [];
          final shown = [
            for (final t in titles)
              if ((q['q'] == null || t.title.toLowerCase().contains(q['q']!.toLowerCase())) &&
                  (types.isEmpty || types.contains(t.type)) &&
                  (r.uri.queryParametersAll['genre'] ?? const []).every(t.genres.contains))
                t,
          ];
          _json(res, mbSearch(shown, int.parse(q['page'] ?? '1'), int.parse(q['limit'] ?? '50'), base: '$base/mb'));
        case ['mb', 'v1', 'series', final id]:
          final t = titles.where((t) => '${t.id}' == id).firstOrNull;
          if (t == null) {
            res.statusCode = 404;
            return;
          }
          _json(res, {'status': 200, 'data': mbSeries(t, base: '$base/mb')});
        case ['mb', 'v1', 'series', final id, 'similar']:
          _json(res, {
            'status': 200,
            'data': [for (final t in titles) if ('${t.id}' != id) {'score': 0.5, 'series': mbSeries(t, base: '$base/mb')}],
          });
        case ['mb', 'v1', 'source', 'manga-updates', final id]:
          _json(res, mbSource(titles.where((t) => t.muId == id).firstOrNull, base: '$base/mb'));
        case ['mu', 'v1', 'releases', 'search'] when r.method == 'POST':
          await utf8.decoder.bind(r).join();
          _json(res, muReleases([for (final t in titles) t.mu], 1));
        case ['mb', 'cover', final width, final file] when width.startsWith('w') && file.endsWith('.jpg'):
          final id = int.tryParse(file.substring(0, file.length - 4));
          if (id == null || !titles.any((t) => t.id == id)) {
            res.statusCode = 404;
            return;
          }
          res.headers.contentType = ContentType('image', 'jpeg');
          res.add(_images['mb-$width-$id'] ??= img.encodeJpg(_draw(id, 0, cover: true)));
        case ['img', final id, 'large.png'] when catalogue.any((s) => s.id == id):
          res.headers.contentType = ContentType('image', 'png');
          res.add(_images['large-$id'] ??= img.encodePng(img.copyResize(_draw(int.parse(id), 0, cover: true), width: 900)));
        case ['img', final id, 'cover.png']:
          _png(res, 'cover-$id', () => _draw(id.hashCode, 0, cover: true));
        case ['img', 'notice.png']:
          _png(res, notice, () => _draw(99, 9));
        case ['img', _, _, _] when guardsPages && r.headers.value('referer') != '$base/':
          res.statusCode = HttpStatus.found;
          res.headers.set('location', '$base/img/notice.png');
        case ['img', final id, final chapter, final file] when file.endsWith('.png'):
          final page = int.tryParse(file.substring(0, file.length - 4));
          final s = catalogue.where((s) => s.id == id).firstOrNull;
          final c = chapter.startsWith('c') ? int.tryParse(chapter.substring(1)) : null;
          if (s == null || page == null || c == null || c < 1 || c > s.chapters + more || page < 1 || page > s.pages) {
            res.statusCode = 404;
            return;
          }
          if (holdPages case final hold?) await hold.future;
          if (pace case final apart?) await (_paced = _paced.then((_) => Future<void>.delayed(apart)));
          final key = '$id/$chapter/$page', left = cut[path] ?? 0;
          if (left > 0) {
            cut[path] = left - 1;
            final whole = _images[key] ??= img.encodePng(_draw(id.hashCode + c * 7, page));
            res.headers.contentType = ContentType('image', 'png');
            res.add(whole.sublist(0, whole.length ~/ 2));
            return;
          }
          _png(res, key, () => _draw(id.hashCode + c * 7, page));
        default:
          res.statusCode = 404;
      }
    } finally {
      await res.close().catchError((_) {});
    }
  }

  Map<String, Object?> _series(FakeSeries s) =>
      {'id': s.id, 'title': renamed[s.id] ?? s.title, 'tags': s.tags, 'description': 'A made-up series called ${s.title}.'};

  static void _json(HttpResponse res, Object body) {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
  }

  void _png(HttpResponse res, String key, img.Image Function() draw) {
    res.headers.contentType = ContentType('image', 'png');
    res.add(_images[key] ??= img.encodePng(draw()));
  }

  /// A page that can be told apart from the others: its colour from [seed], and [page] dark
  /// bands across it.
  static img.Image _draw(int seed, int page, {bool cover = false}) {
    final w = cover ? 300 : 400, h = cover ? 450 : 600;
    final image = img.Image(width: w, height: h);
    img.fill(image, color: img.ColorRgb8(80 + seed % 150, 80 + seed * 3 % 150, 80 + seed * 7 % 150));
    for (var b = 0; b < page; b++) {
      img.fillRect(image, x1: 0, y1: 40 + b * 60, x2: w - 1, y2: 70 + b * 60, color: img.ColorRgb8(20, 20, 20));
    }
    return image;
  }
}
