import 'dart:convert';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';

import '../core/image_size.dart';
import '../core/models.dart';
import '../sources/source.dart';

/// See docs/EXTENSIONS.md.
const honApi = 1;

const honCapabilities = {'favorites', 'favoriteFolders', 'editFavorites', 'suggest', 'blacklist'};

/// What an extension may list in `requires`: parts of the protocol added after api 1 shipped.
const honFeatures = {'updates', 'chapterPages', 'uint8array', 'themes', 'selectors4', 'imageLimits', 'sealedPages', 'plainBrowser'};

/// The engine's checks plus Hon's. Throws [ExtensionException] (`load`).
Map<String, Object?> checkHonManifest(Map<String, Object?> m) {
  Never bad(String why) => throw ExtensionException(ExtensionException.load, 'Not a Hon extension: $why');
  final api = m['api'];
  if (api is! int || api < 1) bad('manifest.api must be $honApi');
  if (api > honApi) {
    throw ExtensionException(ExtensionException.load,
        '${m['name']} needs a newer Hon (protocol $api; this Hon speaks $honApi). Update Hon to use it.');
  }
  for (final l in _list(m['links'])) {
    if (l is! Map || l['match'] is! String || l['id'] is! String) bad('manifest.links entries need match and id');
    try {
      RegExp(l['match'] as String);
    } on FormatException {
      bad('manifest.links has a bad pattern: ${l['match']}');
    }
  }
  for (final name in ['sorts', 'feeds']) {
    for (final s in _list(m[name])) {
      if (s is! Map || s['key'] is! String || s['label'] is! String) bad('manifest.$name entries need key and label');
    }
  }
  final keys = <String>{};
  for (final f in _list(m['filters'])) {
    if (f is! Map || f['key'] is! String || !SearchFilter.types.contains(f['type'])) {
      bad('manifest.filters entries need a key and a type (${SearchFilter.types.join(', ')})');
    }
    if (!keys.add(f['key'] as String)) bad('manifest.filters has ${f['key']} twice');
    if ((f['type'] == 'select' || f['type'] == 'multiselect') && _list(f['options']).isEmpty) {
      bad('manifest.filters: ${f['key']} needs options');
    }
    for (final o in _list(f['options'])) {
      if (o is! Map || o['value'] is! String) bad('manifest.filters: ${f['key']} options need a value');
    }
  }
  if (m['alsoOn'] != null && (m['alsoOn'] is! List || _list(m['alsoOn']).any((x) => x is! String))) {
    bad('manifest.alsoOn must be a list of extension ids');
  }
  for (final i in _list(m['images'])) {
    if (i is! Map || i['host'] is! String || i['headers'] is! Map) bad('manifest.images entries need host and headers');
  }
  // Capabilities this Hon doesn't know are left unused, so an extension can offer something new
  // and still run on older Hon. What it can't run without goes in `requires`.
  if (m['capabilities'] != null && (m['capabilities'] is! List || _list(m['capabilities']).any((c) => c is! String))) {
    bad('manifest.capabilities must be a list of names');
  }
  if (m['requires'] != null && (m['requires'] is! List || _list(m['requires']).any((c) => c is! String))) {
    bad('manifest.requires must be a list of names');
  }
  final missing = [for (final f in _list(m['requires'])) if (!honFeatures.contains(f)) f];
  if (missing.isNotEmpty) {
    throw ExtensionException(ExtensionException.load,
        '${m['name']} needs a newer Hon (it uses ${missing.join(', ')}). Update Hon to use it.');
  }
  if (m['icon'] != null && iconBytes(m['icon']) == null) {
    bad('manifest.icon must be a data: link to a PNG, JPEG or WebP image of at most ${maxIconBytes ~/ 1024} KB');
  }
  if (m['site'] != null && siteOf(m) == null) bad('manifest.site must be an https link');
  if (m['support'] != null && supportOf(m) == null) bad('manifest.support must be an https link');
  return m;
}

/// Where the author takes problem reports, from `support`.
Uri? supportOf(Map<String, Object?> m) {
  final u = m['support'] is String ? Uri.tryParse(m['support'] as String) : null;
  return u != null && u.isScheme('https') && u.host.isNotEmpty ? u : null;
}

/// A new issue on [support] with [title] and [body] filled in, when it's a GitHub or GitLab
/// repo or issues page; [support] itself otherwise. Bodies are cut to what fits in a link.
Uri reportLink(Uri support, String title, String body) {
  final seg = [...support.pathSegments.where((x) => x.isNotEmpty)];
  final forge = support.host == 'github.com' ? 'github' : (support.host == 'gitlab.com' ? 'gitlab' : null);
  if (forge == null || seg.length < 2) return support;
  if (body.length > 6000) body = '${body.substring(0, 6000)}\n…';
  final repo = seg.take(2).join('/');
  return forge == 'github'
      ? Uri.https('github.com', '/$repo/issues/new', {'title': title, 'body': body})
      : Uri.https('gitlab.com', '/$repo/-/issues/new', {'issue[title]': title, 'issue[description]': body});
}

const maxIconBytes = 64 * 1024;
final _icons = <String, Uint8List?>{};

/// From a base64 data: link, or null.
Uint8List? iconBytes(Object? icon) {
  if (icon is! String) return null;
  return _icons.putIfAbsent(icon, () {
    final m = RegExp(r'^data:image/(png|jpeg|webp);base64,([A-Za-z0-9+/=\s]+)$').firstMatch(icon);
    if (m == null) return null;
    try {
      final b = base64.decode(m[2]!.replaceAll(RegExp(r'\s'), ''));
      return b.isEmpty || b.length > maxIconBytes ? null : b;
    } on FormatException {
      return null;
    }
  });
}

/// `site`, else the first of `hosts`.
Uri? siteOf(Map<String, Object?> m) {
  final site = m['site'];
  if (site != null) {
    final u = site is String ? Uri.tryParse(site) : null;
    return u != null && u.isScheme('https') && u.host.isNotEmpty ? u : null;
  }
  final hosts = Extension.hostsOf(m);
  return hosts.isEmpty ? null : Uri.https(hosts.first, '/');
}


List<Object?> _list(Object? v) => v is List ? v : const [];

/// What `pages` gives for one: an [ImageRef], or a [PageLater].
sealed class PageRef {
  static PageRef? parse(Object? v) => v is Map && v['url'] == null && v['later'] != null ? PageLater(v['later']!) : ImageRef.parse(v);
}

/// A page whose address holds only for a moment: `page` is asked for it, with [later], right
/// before it's downloaded.
class PageLater extends PageRef {
  final Object later;
  PageLater(this.later);
}

/// A URL, or `{url, headers}`.
class ImageRef extends PageRef {
  final Uri url;
  final Map<String, String> headers;

  /// Repeating XOR key; Hon undoes it.
  final Uint8List? xor;

  /// Whatever the extension's `unscramble` needs to put the page back together; null when it's whole.
  final Object? scramble;

  /// Opens the file, encrypted with `aes128gcm`.
  final Uint8List? key;

  /// How many bytes from the file's end the extension's `tail` reads the rest from; 0 for none.
  final int tail;

  /// The page's own, when the site says it.
  final PageSize? size;
  ImageRef(this.url, {this.headers = const {}, this.xor, this.scramble, this.key, this.tail = 0, this.size});

  bool get needsFix => xor != null || scramble != null || key != null || tail > 0 || size != null;

  static const _maxTail = 1 << 16;

  static Uint8List? keyBytes(Object? v) => switch (v) {
        String s when RegExp(r'^([0-9a-fA-F]{2})+$').hasMatch(s) =>
          Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]),
        List l when l.isNotEmpty && l.every((b) => b is int && b >= 0 && b < 256) => Uint8List.fromList(l.cast<int>()),
        _ => null,
      };

  static ImageRef? parse(Object? v, {Uri? base}) {
    final (String? raw, Object? h) = switch (v) {
      String s => (s, null),
      Map m => (m['url'] as String?, m['headers']),
      _ => (null, null),
    };
    if (raw == null || raw.isEmpty) return null;
    var u = Uri.tryParse(raw);
    if (u == null) return null;
    if (base != null) u = base.resolveUri(u);
    if (!u.isScheme('http') && !u.isScheme('https')) return null;
    final headers = {if (h is Map) for (final e in h.entries) '${e.key}': '${e.value}'};
    if (v is! Map) return ImageRef(u, headers: headers);
    final seal = v['seal'], w = v['width'], height = v['height'], tail = v['tail'];
    final key = seal is Map ? keyBytes(seal['aes128gcm']) : null;
    if (seal != null && key == null) return null;
    return ImageRef(u,
        headers: headers,
        xor: keyBytes(v['xor']),
        scramble: v['scramble'],
        key: key,
        tail: tail is num ? tail.toInt().clamp(0, _maxTail) : 0,
        size: w is num && height is num && w >= 1 && height >= 1 ? (width: w.toInt(), height: height.toInt()) : null);
  }
}

/// Throws [FormatException] without an id and title.
Gallery itemToGallery(Object? raw, String source) {
  if (raw is! Map) throw const FormatException('The extension returned something that is not an item');
  final id = raw['id'], title = raw['title'];
  if (id is! String || id.isEmpty) throw const FormatException('An item has no id');
  final posted = raw['posted'];
  final names = _names(raw['altTitles']);
  return Gallery(
    source: source,
    id: id,
    title: title is String ? title : '',
    titleAlt: _s(raw['altTitle']).isNotEmpty ? _s(raw['altTitle']) : (names.firstOrNull?.title ?? ''),
    names: names,
    category: _s(raw['category']),
    uploader: _s(raw['uploader']),
    thumb: ImageRef.parse(raw['thumb'])?.url.toString() ?? '',
    cover: ImageRef.parse(raw['cover'])?.url.toString() ?? '',
    url: _s(raw['url']),
    description: _s(raw['description']).trim(),
    pages: (raw['pages'] as num?)?.toInt() ?? 0,
    favorites: (raw['favorites'] as num?)?.toInt() ?? 0,
    rating: ((raw['rating'] as num?)?.toDouble() ?? 0).clamp(0, 5),
    posted: _date(posted),
    tags: [
      for (final t in _list(raw['tags']))
        if (t is String && t.trim().isNotEmpty) Tag.parse(t),
    ],
    accountBlacklisted: raw['blacklisted'] == true,
    kind: raw['kind'] == 'series' ? 'series' : 'gallery',
    chapters: chaptersIn(raw['chapters']),
  );
}

/// An item's `chapters`, or what they were already made into ([AnswerReader]).
List<Chapter> chaptersIn(Object? raw) => raw is List<Chapter>
    ? raw
    : [
        for (final c in _list(raw))
          if (c is Map && c['id'] is String && (c['id'] as String).isNotEmpty)
            Chapter(
              id: c['id'] as String,
              title: _s(c['title']),
              number: (c['number'] as num?)?.toDouble(),
              posted: _date(c['posted']),
              pages: (c['pages'] as num?)?.toInt() ?? 0,
              language: _s(c['language']).trim().toLowerCase(),
              groups: [
                for (final g in _list(c['groups']))
                  if (g is String && g.trim().isNotEmpty) g.trim(),
              ],
            ),
      ];

DateTime? _date(Object? v) => switch (v) {
      num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      String s => dateIn(s),
      _ => null,
    };

/// [DateTime.tryParse], quicker for what JavaScript's toISOString gives ("2021-06-15T10:00:00.000Z"):
/// it's most of the time a long chapter list takes to read.
DateTime? dateIn(String s) {
  final n = s.length;
  if (n != 20 && n != 24 || s.codeUnitAt(n - 1) != 0x5A) return DateTime.tryParse(s);
  const shape = '0000-00-00T00:00:00.000';
  for (var i = 0; i < n - 1; i++) {
    final c = s.codeUnitAt(i), want = shape.codeUnitAt(i);
    if (want == 0x30 ? c < 0x30 || c > 0x39 : c != want) return DateTime.tryParse(s);
  }
  int at(int from, int to) {
    var v = 0;
    for (var i = from; i < to; i++) {
      v = v * 10 + s.codeUnitAt(i) - 0x30;
    }
    return v;
  }

  return DateTime.utc(at(0, 4), at(5, 7), at(8, 10), at(11, 13), at(14, 16), at(17, 19), n == 24 ? at(20, 23) : 0);
}

String _s(Object? v) => v is String ? v : '';

/// `altTitles`: names, each a string or `{ title, lang }`. Sites list a few dozen at most.
List<AltName> _names(Object? v) {
  final out = <AltName>[], seen = <String>{};
  for (final n in _list(v).take(200)) {
    final (t, l) = switch (n) {
      String t => (t, ''),
      {'title': String t} => (t, n['lang'] is String ? (n['lang'] as String).trim().toLowerCase() : ''),
      _ => ('', ''),
    };
    final title = t.trim();
    if (title.isEmpty || title.length > 300 || !seen.add(title.toLowerCase())) continue;
    out.add(AltName(title, l.length <= 12 ? l : ''));
  }
  return out;
}

class LinkPatterns {
  final List<(RegExp, String)> _p;
  LinkPatterns(Map<String, Object?> manifest)
      : _p = [
          for (final l in _list(manifest['links']))
            if (l is Map) (RegExp(l['match'] as String), l['id'] as String),
        ];

  String? idFor(String text) {
    final t = text.trim();
    for (final (re, template) in _p) {
      final m = re.firstMatch(t);
      if (m == null) continue;
      return template.replaceAllMapped(RegExp(r'\$(\d)'), (g) {
        final i = int.parse(g[1]!);
        return i <= m.groupCount ? m.group(i) ?? '' : '';
      });
    }
    return null;
  }
}
