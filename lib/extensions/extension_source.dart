import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';
import 'package:page_codec/page_codec.dart' show PageCodecException;

import '../core/image_size.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/unscramble.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'protocol.dart';
import '../core/l10n.dart';
import '../core/telemetry.dart';

/// See docs/EXTENSIONS.md.
class ExtensionSource extends Source {
  final Extension ext;
  final LinkPatterns _links;
  final Set<String> _caps;
  final _favorite = <String, bool>{};

  String append = '';

  /// Given with image URLs, newest last.
  final _imageHeaders = <String, Map<String, String>>{};
  final _fixes = <String, ImageRef>{};

  /// Per gallery key, newest last.
  final _pageLists = <String, List<PageRef>>{};
  Future<Set<String>>? _methods;

  @override
  final String? codeId;

  ExtensionSource(this.ext, {this.codeId})
      : _links = LinkPatterns(ext.manifest),
        _caps = {for (final c in (ext.manifest['capabilities'] as List?) ?? const []) '$c'};

  Map<String, Object?> get manifest => ext.manifest;

  @override
  String get id => ext.id;
  @override
  String get name => ext.name;
  @override
  bool get signedIn => ext.signedIn;
  @override
  bool get canSignIn => ext.loginCookies.isNotEmpty || ext.loginSecrets.isNotEmpty;
  @override
  Duration get waiting => ext.waiting;
  @override
  DateTime? get asksToWaitUntil => ext.asksToWaitUntil;
  @override
  Duration get heldBack => ext.heldBack;
  @override
  void Function() onCheck(void Function() f) => ext.onCheck(f);
  @override
  bool get hasFavorites => _caps.contains('favorites');
  @override
  bool get canEditFavorites => _caps.contains('editFavorites');
  @override
  bool get hasAccountBlacklist => _caps.contains('blacklist');
  bool get hasSuggestions => _caps.contains('suggest');

  @override
  late final List<String> languages = [for (final l in (manifest['languages'] as List?) ?? const []) if (l is String && l.isNotEmpty) l];

  @override
  Map<String, String> get feeds => {
        for (final f in (manifest['feeds'] as List?) ?? const [])
          if (f is Map && (f['login'] != true || signedIn)) '${f['key']}': '${f['label']}',
      };

  /// Feeds that list the account's own things, shown only when signed in.
  Set<String> get accountFeeds => {
        for (final f in (manifest['feeds'] as List?) ?? const [])
          if (f is Map && f['login'] == true) '${f['key']}',
      };

  @override
  Map<String, String> get sorts => {
        for (final s in (manifest['sorts'] as List?) ?? const [])
          if (s is Map) '${s['key']}': '${s['label']}',
      };

  @override
  late final List<SearchFilter> filters = [for (final f in (manifest['filters'] as List?) ?? const []) ?SearchFilter.parse(f)];

  @override
  List<String> get alsoOn => [for (final id in (manifest['alsoOn'] as List?) ?? const []) '$id'];

  @override
  bool? isFavorite(Gallery g) => _favorite[g.id];

  /// Told when a call fails in a way that a site that works doesn't.
  void Function() onBroken = () {};

  /// Once [stop] stops, the call is given up and throws [Stopped].
  Future<Object?> _call(String method, [List<Object?> args = const [], Stop? stop]) async {
    stop?.check();
    final cancel = Completer<void>();
    final off = stop?.onStop(() {
      if (!cancel.isCompleted) cancel.complete();
    });
    final from = ext.steps.now;
    var failed = false;
    try {
      return await Telemetry.span('ext.$method', () => ext.call(method, args, stop == null ? null : cancel.future), {'src': id});
    } on ExtensionException catch (e) {
      failed = true;
      stop?.check();
      final why = SourceException(e.message, code: e.code, source: id);
      if (!why.siteAnswered) onBroken();
      throw why;
    } finally {
      off?.call();
      if (Telemetry.recording && (failed || ext.steps.now - from >= const Duration(seconds: 20))) {
        Telemetry.log('trace', {'src': id, 'call': method, 'ms': (ext.steps.now - from).inMilliseconds, 'steps': ext.steps.since(from)});
      }
    }
  }

  Gallery _gallery(Object? raw, {bool favorite = false}) {
    try {
      final g = itemToGallery(raw, id);
      final m = raw as Map;
      // Everything in the favorites list is a favorite unless the item says otherwise.
      if (m['favorite'] is bool) {
        _favorite[g.id] = m['favorite'] as bool;
      } else if (favorite) {
        _favorite[g.id] = true;
      }
      for (final k in const ['thumb', 'cover']) {
        if (ImageRef.parse(m[k]) case final image?) _remember(image);
      }
      return g;
    } on FormatException catch (e) {
      onBroken();
      throw SourceException(tr('{site} returned a broken item: {error}', {'site': name, 'error': e.message}));
    }
  }

  ResultPage _page(Object? raw, [SearchQuery? q, bool favorites = false]) {
    if (raw is! Map || raw['items'] is! List) throw SourceException(tr('{site} returned a broken result page', {'site': name}));
    final items = Telemetry.time('results', () => [for (final i in raw['items'] as List) _gallery(i, favorite: favorites)], () => {'src': id, 'n': (raw['items'] as List).length});
    final next = raw['next'];
    return ResultPage(q == null ? items : [for (final g in items) if (inPageRange(g, q)) g],
        next: next == null ? null : jsonEncode(next), total: (raw['total'] as num?)?.toInt());
  }

  static Object? _cursor(String? c) {
    if (c == null) return null;
    try {
      return jsonDecode(c);
    } on FormatException {
      return c;
    }
  }

  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => _page(
      await _call('search', [
        {
          'text': [q.text.trim(), append.trim()].where((t) => t.isNotEmpty).join(' '),
          'include': [for (final t in q.include) Tag.parse(t).key],
          'exclude': [for (final t in q.exclude) Tag.parse(t).key],
          'sort': q.sort,
          'feed': q.feed == 'search' ? '' : q.feed,
          'minPages': q.minPages,
          'maxPages': q.maxPages,
          'filters': {for (final f in filters) f.key: filterValue(f, q)},
        },
        _cursor(cursor),
      ], stop),
      q);

  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    if (!hasFavorites) throw SourceException(tr('{site} has no favorites', {'site': name}));
    return _page(
        await _call('favorites', [
          {'text': query, 'folder': folder},
          _cursor(cursor),
        ], stop),
        null,
        true);
  }

  @override
  bool get hasFavoriteFolders => _caps.contains('favoriteFolders');

  @override
  Future<List<FavoriteFolder>> favoriteFolders() async {
    if (!hasFavoriteFolders) return const [];
    final r = await _call('favoriteFolders');
    return [
      for (final f in r is List ? r : const [])
        if (f is Map && f['id'] != null) (id: '${f['id']}', name: '${f['name'] ?? f['id']}', count: (f['count'] as num?)?.toInt() ?? 0),
    ];
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) => detailInParts(g, null, stop: stop);

  /// Most pages of a chapter list read for one title.
  static const maxChapterPages = 500;

  @override
  Future<Gallery> detailInParts(Gallery g, void Function(Gallery first)? onPart, {Stop? stop}) async {
    final raw = await _call('item', [g.id], stop);
    var d = _gallery(raw);
    var more = raw is Map ? raw['moreChapters'] : null;
    if (more != null && onPart != null) onPart(_asAsked(g, d));
    final seen = {for (final c in d.chapters) c.id};
    for (var n = 0; more != null && n < maxChapterPages; n++) {
      final r = await _call('chapters', [
        {'id': g.id, 'cursor': more},
      ], stop);
      if (r is! Map || r['chapters'] is! List) throw SourceException(tr('{site} returned a broken chapter list', {'site': name}));
      final older = _gallery({'id': g.id, 'title': '', 'chapters': r['chapters']}).chapters.where((c) => seen.add(c.id)).toList();
      d.chapters = [...older, ...d.chapters];
      more = older.isEmpty ? null : r['next'];
    }
    return _asAsked(g, d);
  }

  @override
  Future<Gallery> latest(Gallery known, {Stop? stop}) async {
    final raw = await _call('item', [known.id], stop);
    final d = _gallery(raw);
    if (raw is Map && raw['moreChapters'] != null) {
      final ids = {for (final c in d.chapters) c.id};
      d.chapters = [for (final c in known.chapters) if (!ids.contains(c.id)) c, ...d.chapters];
    }
    return _asAsked(known, d);
  }

  /// A chapter stays that chapter, with the series' newest details.
  static Gallery _asAsked(Gallery g, Gallery d) {
    if (g.chapter.isEmpty) return d;
    final c = d.chapters.where((c) => c.id == g.chapter).firstOrNull ?? g.asChapter;
    return d.chapterOf(c.pages > 0 ? c : c.withPages(g.pages));
  }

  Future<Set<String>> get _methodSet => _methods ??= ext.methods().catchError((Object e) {
        _methods = null;
        throw SourceException(tr('{site} failed to start: {error}', {'site': name, 'error': e}));
      });

  Future<List<PageRef>> _pageList(Gallery g, {bool fresh = false}) async {
    if (fresh) _pageLists.remove(g.key);
    var list = _pageLists.remove(g.key);
    if (list == null) {
      final r = await _call('pages', [
        {'id': g.id, 'chapter': g.chapter.isEmpty ? null : g.chapter},
      ]);
      list = [for (final p in r is List ? r : const []) ?PageRef.parse(p)];
    }
    _pageLists[g.key] = list;
    while (_pageLists.length > 20) {
      _pageLists.remove(_pageLists.keys.first);
    }
    return list;
  }

  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    final g = await super.chapter(series, chapterId);
    // Chapter lists often leave out page counts; pages() knows.
    if (g.pages == 0 && (await _methodSet).contains('pages')) g.pages = (await _pageList(g)).length;
    if (g.pages == 0) throw SourceException(tr('{site} did not say how many pages this chapter has', {'site': name}));
    return g;
  }

  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async {
    final methods = await _methodSet;
    Future<ImageRef?> page([Object? later]) async => ImageRef.parse(await _call('page', [
          {'id': g.id, 'chapter': g.chapter.isEmpty ? null : g.chapter, 'index': index, 'attempt': attempt, 'original': original, 'later': ?later},
        ]));
    final ImageRef? img;
    if (methods.contains('pages')) {
      final list = await _pageList(g, fresh: attempt > 0);
      img = switch (index < list.length ? list[index] : null) {
        PageLater(:final later) => await page(later),
        final ImageRef? given => given,
      };
    } else if (methods.contains('page')) {
      img = await page();
    } else {
      throw SourceException(tr('{site} cannot show pages', {'site': name}));
    }
    if (img == null) throw SourceException(tr('{site} has no page {page}', {'site': name, 'page': index + 1}));
    _remember(img);
    return img.url;
  }

  @override
  Future<Uri?> listedPageUrl(Gallery g, int index) async {
    if (!(await _methodSet).contains('pages')) return null;
    final list = await _pageList(g);
    return switch (index < list.length ? list[index] : null) {
      ImageRef(:final url) => url,
      _ => null,
    };
  }

  @override
  Future<Uint8List> fixPage(Uri url, Uint8List bytes) async {
    final f = _fixes[url.toString()];
    if (f == null) return bytes;
    var (b, scramble, xor) = (bytes, f.scramble, f.xor);
    try {
      if (f.key != null) b = await openPage(b, key: f.key);
      int? length;
      if (f.tail > 0) (length, xor, scramble) = await _tail(url, f, b);
      if (xor != null || length != null) b = await openPage(b, length: length, xor: xor);
    } on PageCodecException catch (e) {
      throw SourceException(tr('{site} could not put the page together: {error}', {'site': name, 'error': e.message}));
    }
    if (scramble == null) return b;
    final plan = await _plan(url, scramble, imageSize(b) ?? (throw SourceException(tr('{site} sent a page that is not a picture', {'site': name}))));
    try {
      return await unscramble(b, plan);
    } on FormatException catch (e) {
      throw SourceException('${e.message} ($name)');
    }
  }

  @override
  Future<PageSize?> pageSize(Uri url, Uint8List start) async {
    final f = _fixes[url.toString()];
    if (f?.size case final said?) return said;
    if (f?.key != null || (f?.tail ?? 0) > 0) return null;
    final size = imageSize(f?.xor == null ? start : xorBytes(start, f!.xor!));
    if (size == null || f?.scramble == null) return size;
    final plan = await _plan(url, f!.scramble!, size);
    return (width: plan.width, height: plan.height);
  }

  /// What the end of [file] says about the rest of it: how long the picture is, its XOR key and how
  /// it's scrambled.
  Future<(int?, Uint8List?, Object?)> _tail(Uri url, ImageRef f, Uint8List file) async {
    final end = Uint8List.fromList(Uint8List.sublistView(file, max(0, file.length - f.tail)));
    final r = await _call('tail', [
      {'bytes': end, 'length': file.length, 'url': url.toString(), 'scramble': f.scramble},
    ]);
    if (r is! Map) return (null, f.xor, f.scramble);
    final length = r['length'];
    if (length != null && (length is! num || length < 1 || length > file.length)) {
      throw SourceException(tr('{site} could not put the page together: {error}', {'site': name, 'error': 'length must be 1 to ${file.length}'}));
    }
    return ((length as num?)?.toInt(), ImageRef.keyBytes(r['xor']) ?? f.xor, r['scramble'] ?? f.scramble);
  }

  /// How the page at [url], [size] as downloaded, is put together.
  Future<Unscramble> _plan(Uri url, Object scramble, PageSize size) async {
    try {
      return Unscramble.parse(
          await _call('unscramble', [
            {'scramble': scramble, 'width': size.width, 'height': size.height, 'url': url.toString()},
          ]),
          size.width,
          size.height);
    } on FormatException catch (e) {
      throw SourceException(tr('{site} could not put the page together: {error}', {'site': name, 'error': e.message}));
    }
  }

  @override
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) async {
    if (!canEditFavorites) return super.setFavorite(g, on, folder: folder);
    await _call('setFavorite', [
      {'id': g.id, 'on': on, 'folder': folder},
    ]);
    _favorite[g.id] = on;
    return on;
  }

  @override
  Uri webUrl(Gallery g) => Uri.tryParse(g.url) ?? Uri();

  @override
  Future<bool> get listsUpdates async {
    try {
      return (await _methodSet).contains('updates');
    } on SourceException {
      return false;
    }
  }

  @override
  Future<UpdatedPage> updated(DateTime since, {String? cursor}) async {
    final r = await _call('updates', [
      {'since': since.millisecondsSinceEpoch},
      _cursor(cursor),
    ]);
    if (r is! Map || r['items'] is! List) throw SourceException(tr('{site} returned a broken result page', {'site': name}));
    final next = r['next'];
    return (
      items: [
        for (final i in r['items'] as List)
          if (i is Map && i['id'] is String && (i['id'] as String).isNotEmpty) (id: i['id'] as String, updated: _date(i['updated'])),
      ],
      next: next == null ? null : jsonEncode(next),
    );
  }

  static DateTime? _date(Object? v) => switch (v) {
        num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
        String s => DateTime.tryParse(s),
        _ => null,
      };

  @override
  Future<List<({Tag tag, int count})>> suggest(String q) async {
    if (!hasSuggestions) return const [];
    final r = await _call('suggest', [q]);
    return [
      for (final s in r is List ? r : const [])
        if (s is Map && s['tag'] is String) (tag: Tag.parse(s['tag'] as String), count: (s['count'] as num?)?.toInt() ?? 0),
    ];
  }

  @override
  Future<List<Tag>> accountBlacklist() async {
    if (!hasAccountBlacklist) return const [];
    final r = await _call('blacklist');
    return [for (final t in r is List ? r : const []) if (t is String && t.isNotEmpty) Tag.parse(t)];
  }

  @override
  Gallery? parseLink(String text) {
    final itemId = _links.idFor(text);
    if (itemId == null || itemId.isEmpty) return null;
    return Gallery(source: id, id: itemId, title: text.trim(), url: text.trim());
  }

  void _remember(ImageRef img) {
    final k = img.url.toString();
    _fixes.remove(k);
    if (img.needsFix) {
      _fixes[k] = img;
      while (_fixes.length > 2000) {
        _fixes.remove(_fixes.keys.first);
      }
    }
    _imageHeaders.remove(k);
    if (img.headers.isEmpty) return;
    _imageHeaders[k] = img.headers;
    while (_imageHeaders.length > 2000) {
      _imageHeaders.remove(_imageHeaders.keys.first);
    }
  }

  /// The manifest's `images`: a host, what its subdomains end in, and the headers.
  late final _hostHeaders = [
    for (final i in (manifest['images'] as List?) ?? const [])
      if (i is Map)
        if ('${i['host']}'.toLowerCase() case final h)
          (h, '.$h', {for (final e in (i['headers'] as Map).entries) '${e.key}'.toLowerCase(): '${e.value}'}),
  ];

  /// For loads the app makes itself (thumbnails, pages): the manifest's `images` headers for the
  /// host, headers given with that URL, and the extension's cookies.
  Map<String, String> headersFor(Uri u) {
    final host = u.host.toLowerCase();
    final out = <String, String>{};
    for (final (h, under, headers) in _hostHeaders) {
      if (host == h || host.endsWith(under)) out.addAll(headers);
    }
    for (final e in (_imageHeaders[u.toString()] ?? const {}).entries) {
      out[e.key.toLowerCase()] = e.value;
    }
    final cookies = ext.cookieHeader(u);
    if (cookies.isNotEmpty) out['cookie'] = out['cookie'] == null ? cookies : '${out['cookie']}; $cookies';
    // The clearance cookie is tied to the browser that passed the check; no other will do.
    final agent = ext.agentFor(u);
    if (agent != null) out['user-agent'] = agent;
    return out;
  }
}
