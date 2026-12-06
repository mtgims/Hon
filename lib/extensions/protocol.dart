import 'dart:convert';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart';

import '../core/models.dart';
import '../sources/source.dart';

/// The protocol version this Hon speaks (docs/EXTENSIONS.md).
const honApi = 1;

const honCapabilities = {'favorites', 'favoriteFolders', 'editFavorites', 'suggest', 'blacklist'};

/// The engine's manifest checks plus Hon's own. Throws [ExtensionException] (`load`).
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
  for (final c in _list(m['capabilities'])) {
    if (!honCapabilities.contains(c)) bad('unknown capability $c');
  }
  if (m['icon'] != null && iconBytes(m['icon']) == null) {
    bad('manifest.icon must be a data: link to a PNG, JPEG or WebP image of at most ${maxIconBytes ~/ 1024} KB');
  }
  if (m['site'] != null && siteOf(m) == null) bad('manifest.site must be an https link');
  return m;
}

const maxIconBytes = 64 * 1024;
final _icons = <String, Uint8List?>{};

/// The image in a manifest's `icon` (a base64 data: link), or null.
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

/// Where "Open site" goes: `site`, or else the first of `hosts`.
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

/// An image as an extension gives it: a URL, or `{url, headers}`.
class ImageRef {
  final Uri url;
  final Map<String, String> headers;

  /// Bytes the file is XORed with, repeated; Hon undoes it.
  final Uint8List? xor;

  /// Anything the extension's `unscramble` needs to put the page back together; null when the
  /// picture is whole.
  final Object? scramble;
  const ImageRef(this.url, [this.headers = const {}, this.xor, this.scramble]);

  bool get needsFix => xor != null || scramble != null;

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
    final x = v is Map ? v['xor'] : null;
    return ImageRef(u, {if (h is Map) for (final e in h.entries) '${e.key}': '${e.value}'}, switch (x) {
      String s when RegExp(r'^([0-9a-fA-F]{2})+$').hasMatch(s) =>
        Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]),
      List l when l.isNotEmpty && l.every((b) => b is int && b >= 0 && b < 256) => Uint8List.fromList(l.cast<int>()),
      _ => null,
    }, v is Map ? v['scramble'] : null);
  }
}

/// A protocol item as a [Gallery]. Throws [FormatException] without an id and title.
Gallery itemToGallery(Object? raw, String source) {
  if (raw is! Map) throw const FormatException('The extension returned something that is not an item');
  final id = raw['id'], title = raw['title'];
  if (id is! String || id.isEmpty) throw const FormatException('An item has no id');
  final posted = raw['posted'];
  return Gallery(
    source: source,
    id: id,
    title: title is String ? title : '',
    titleAlt: _s(raw['altTitle']),
    category: _s(raw['category']),
    uploader: _s(raw['uploader']),
    thumb: ImageRef.parse(raw['thumb'])?.url.toString() ?? '',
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
    chapters: [
      for (final c in _list(raw['chapters']))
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
    ],
  );
}

DateTime? _date(Object? v) => switch (v) {
      num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      String s => DateTime.tryParse(s),
      _ => null,
    };

String _s(Object? v) => v is String ? v : '';

/// The manifest's `links`, compiled.
class LinkPatterns {
  final List<(RegExp, String)> _p;
  LinkPatterns(Map<String, Object?> manifest)
      : _p = [
          for (final l in _list(manifest['links']))
            if (l is Map) (RegExp(l['match'] as String), l['id'] as String),
        ];

  /// The item id [text] points to, or null.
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
