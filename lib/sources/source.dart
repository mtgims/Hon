import 'dart:typed_data';

import '../core/models.dart';
import '../core/query.dart';

class ResultPage {
  final List<Gallery> items;
  final String? next; // opaque cursor, null = end
  final int? total;
  ResultPage(this.items, {this.next, this.total});
}

typedef FavoriteFolder = ({String id, String name, int count});

/// An option a source offers for each search, beyond tags, sort and pages: a minimum rating,
/// which categories to show… Saved with the search, so tabs can differ.
class SearchFilter {
  static const types = {'toggle', 'select', 'multiselect', 'number', 'text'};

  final String key, type, label, help;
  final List<({String value, String label})> options;

  /// What the source does when nobody chose: the manifest's default, normalized.
  final Object? fallback;

  SearchFilter(this.key, this.type, {String? label, this.help = '', this.options = const [], Object? fallback})
      : label = label ?? key,
        fallback = _normalize(type, options, fallback) ?? _empty(type);

  /// From a manifest entry; null when it isn't a usable filter.
  static SearchFilter? parse(Object? m) {
    if (m is! Map || m['key'] is! String || !types.contains(m['type'])) return null;
    return SearchFilter(m['key'] as String, m['type'] as String,
        label: m['label'] is String ? m['label'] as String : null,
        help: m['help'] is String ? m['help'] as String : '',
        options: [
          for (final o in m['options'] is List ? m['options'] as List : const [])
            if (o is Map && o['value'] != null) (value: '${o['value']}', label: '${o['label'] ?? o['value']}'),
        ],
        fallback: m['default']);
  }

  static Object? _empty(String type) => switch (type) {
        'toggle' => false,
        'multiselect' => const <String>[],
        'text' => '',
        _ => null,
      };

  static Object? _normalize(String type, List<({String value, String label})> options, Object? v) {
    bool known(String x) => options.any((o) => o.value == x);
    return switch (type) {
      'toggle' => v is bool ? v : null,
      'number' => v is num ? v : (v is String ? num.tryParse(v.trim()) : null),
      'text' => v is String ? v : null,
      'select' => v != null && known('$v') ? '$v' : null,
      'multiselect' => v is List ? [for (final o in options) if (v.map((x) => '$x').contains(o.value)) o.value] : null,
      _ => null,
    };
  }

  /// [v] in this filter's type, or null when it doesn't fit.
  Object? normalize(Object? v) => _normalize(type, options, v);

  bool same(Object? a, Object? b) =>
      a is List && b is List ? a.length == b.length && a.every(b.contains) : a == b;

  /// A short description of [v], for tab names.
  String describe(Object? v) {
    String name(String x) => options.firstWhere((o) => o.value == x, orElse: () => (value: x, label: x)).label;
    return switch (v) {
      true => label,
      false => 'not $label',
      List l when l.isEmpty => '$label: none',
      List l => '$label: ${l.map((x) => name('$x')).join(', ')}',
      String s when type == 'select' => '$label: ${name(s)}',
      _ => '$label: $v',
    };
  }
}

class SourceException implements Exception {
  final String message;

  /// Why, when the source says: `login`, `notFound`, `limit` or its own.
  final String? code;

  /// The source that failed, when known: a browser check is passed for it.
  final String? source;
  SourceException(this.message, {this.code, this.source});

  /// The site wants its browser check passed (Cloudflare's, or its own).
  bool get needsCheck => code == 'browserCheck';
  @override
  String toString() => message;
}

abstract class Source {
  String get id;
  String get name;
  bool get signedIn;
  bool get hasFavorites;
  bool get canEditFavorites => false;

  /// The account sorts its favorites into folders.
  bool get hasFavoriteFolders => false;
  Future<List<FavoriteFolder>> favoriteFolders() async => const [];

  /// How long the site's request limits are holding this source's requests back.
  Duration get waiting => Duration.zero;

  /// Languages its titles come in (codes like `en`), when it says.
  List<String> get languages => const [];

  /// Lists besides normal search: key -> label.
  Map<String, String> get feeds => const {};

  /// Result orders: key -> label. The first is the default.
  Map<String, String> get sorts => const {};

  /// Options for each search, beyond tags, sort and pages.
  List<SearchFilter> get filters => const [];

  /// Other sources that know the same galleries by the same ids (a site and its mirror), to
  /// offer when one isn't available here.
  List<String> get alsoOn => const [];

  /// The user's own defaults for [filters], used when a search doesn't set one.
  Map<String, Object?> defaultFilters = {};

  /// What [f] is for [q]: the search's choice, else the user's default, else the source's.
  Object? filterValue(SearchFilter f, SearchQuery q) =>
      f.normalize(q.filters[f.key]) ?? f.normalize(defaultFilters[f.key]) ?? f.fallback;

  /// What [q] sets [f] to, when that differs from the default; null otherwise.
  String? filterChange(SearchFilter f, SearchQuery q) {
    final v = f.normalize(q.filters[f.key]);
    return v == null || f.same(v, f.normalize(defaultFilters[f.key]) ?? f.fallback) ? null : f.describe(v);
  }

  /// Whether [g] is in the account's favorites; null when unknown.
  bool? isFavorite(Gallery g) => null;

  /// Tags the account blacklists on the site, for importing as rules.
  bool get hasAccountBlacklist => false;
  Future<List<Tag>> accountBlacklist() async => const [];

  Future<ResultPage> search(SearchQuery q, {String? cursor});
  /// [folder] is a [favoriteFolders] id, or empty for all of them.
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = ''});
  Future<Gallery> detail(Gallery g);

  /// Chapter [chapterId] of [series], with its page count, ready to read or download.
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    final c = series.chapters.where((c) => c.id == chapterId).firstOrNull ??
        (throw SourceException('$name no longer lists this chapter', code: 'notFound'));
    return series.chapterOf(c);
  }

  /// URL of page [index] (0-based). [attempt] > 0 asks for another server.
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false});

  /// The page picture as it should look, from the [bytes] downloaded from [url]: some sites
  /// scramble theirs.
  Future<Uint8List> fixPage(Uri url, Uint8List bytes) async => bytes;
  /// [folder] is empty when the user didn't pick one.
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) =>
      throw SourceException('$name favorites are read-only in this app');
  Uri webUrl(Gallery g);

  /// Tags matching what the user is typing; count 0 = unknown.
  Future<List<({Tag tag, int count})>> suggest(String q) async => const [];

  /// Returns a gallery stub if [text] is a link or code for this source.
  Gallery? parseLink(String text);
}

/// Installed sources that list [g] under the same id, by [Source.alsoOn].
List<Source> elsewhere(Gallery g, Map<String, Source> sources) => [
      for (final id in sources[g.source]?.alsoOn ?? const <String>[])
        if (id != g.source) ?sources[id],
    ];

/// [g] as [to] knows it.
Gallery galleryOn(Gallery g, Source to) => Gallery.fromJson({...g.toJson(), 'source': to.id, 'url': ''});
