import 'dart:typed_data';

import '../core/image_size.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/l10n.dart';
import '../core/work.dart';

class ResultPage {
  final List<Gallery> items;
  final String? next; // opaque cursor, null at the end
  final int? total;
  ResultPage(this.items, {this.next, this.total});
}

typedef FavoriteFolder = ({String id, String name, int count});

/// Titles a site updated, newest first; [updated] may be by the day only, or unknown.
typedef UpdatedPage = ({List<({String id, DateTime? updated})> items, String? next});

/// Per-search option beyond tags, sort and pages (minimum rating, categories…). Saved with the
/// search, so tabs can differ.
class SearchFilter {
  static const types = {'toggle', 'select', 'multiselect', 'number', 'text'};

  final String key, type, label, help;
  final List<({String value, String label})> options;

  /// The manifest's default, normalized.
  final Object? fallback;

  SearchFilter(this.key, this.type, {String? label, this.help = '', this.options = const [], Object? fallback})
      : label = label ?? key,
        fallback = _normalize(type, options, fallback) ?? _empty(type);

  /// Null when it isn't a usable filter.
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

  /// Null when [v] doesn't fit.
  Object? normalize(Object? v) => _normalize(type, options, v);

  bool same(Object? a, Object? b) =>
      a is List && b is List ? a.length == b.length && a.every(b.contains) : a == b;

  /// Short, for tab names.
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

  /// `login`, `notFound`, `limit` or the source's own.
  final String? code;

  /// So a browser check can be passed for it.
  final String? source;
  SourceException(this.message, {this.code, this.source});

  bool get needsCheck => code == 'browserCheck';

  /// The site answered, with one of the errors a site that works gives too.
  bool get siteAnswered => const {'login', 'notFound', 'limit', 'browserCheck'}.contains(code);
  @override
  String toString() => message;
}

abstract class Source {
  String get id;
  String get name;
  bool get signedIn;

  /// Whether Hon has a way to sign in to it.
  bool get canSignIn => false;
  bool get hasFavorites;
  bool get canEditFavorites => false;

  bool get hasFavoriteFolders => false;
  Future<List<FavoriteFolder>> favoriteFolders() async => const [];

  /// How long the site's rate limits are holding requests back.
  Duration get waiting => Duration.zero;

  /// Until when one of its sites asked for no requests, when that's too long to wait out.
  DateTime? get asksToWaitUntil => null;

  /// How long in all its rate limits held requests back since Hon started: Hon's own queue, not
  /// the site's answers.
  Duration get heldBack => Duration.zero;

  /// Calls [f] each time one of its requests starts waiting on a browser check, and at once if
  /// one is waiting now. Returns what takes it back.
  void Function() onCheck(void Function() f) => () {};

  /// Codes like `en`, when the source says.
  List<String> get languages => const [];

  /// Lists besides search: key -> label.
  Map<String, String> get feeds => const {};

  /// key -> label; the first is the default.
  Map<String, String> get sorts => const {};

  List<SearchFilter> get filters => const [];

  /// Sources that know the same galleries by the same ids (a site and its mirror), offered when
  /// one isn't available here.
  List<String> get alsoOn => const [];

  /// The user's defaults for [filters].
  Map<String, Object?> defaultFilters = {};

  /// The search's choice, else the user's default, else the source's.
  Object? filterValue(SearchFilter f, SearchQuery q) =>
      f.normalize(q.filters[f.key]) ?? f.normalize(defaultFilters[f.key]) ?? f.fallback;

  /// Null unless [q] sets [f] to something other than the default.
  String? filterChange(SearchFilter f, SearchQuery q) {
    final v = f.normalize(q.filters[f.key]);
    return v == null || f.same(v, f.normalize(defaultFilters[f.key]) ?? f.fallback) ? null : f.describe(v);
  }

  /// Null when unknown.
  bool? isFavorite(Gallery g) => null;

  bool get hasAccountBlacklist => false;
  Future<List<Tag>> accountBlacklist() async => const [];

  /// The long calls take a [Stop]: once it stops, the source gives up the call and throws
  /// [Stopped].
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop});
  /// [folder] is a [favoriteFolders] id, or empty for all.
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop});
  Future<Gallery> detail(Gallery g, {Stop? stop});

  /// As [detail], showing [onPart] the first part when a long chapter list comes in parts.
  Future<Gallery> detailInParts(Gallery g, void Function(Gallery first)? onPart, {Stop? stop}) => detail(g, stop: stop);

  /// For checking for new chapters: asks only for the newest chapters when the site sends its
  /// list in parts, and keeps the older ones [known] has.
  Future<Gallery> latest(Gallery known, {Stop? stop}) => detail(known, stop: stop);

  /// With its page count, ready to read or download.
  Future<Gallery> chapter(Gallery series, String chapterId) async {
    final c = series.chapters.where((c) => c.id == chapterId).firstOrNull ??
        (throw SourceException(tr('{site} no longer lists this chapter', {'site': name}), code: 'notFound'));
    return series.chapterOf(c);
  }

  /// 0-based. [attempt] > 0 asks for another server.
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false});

  /// The page's address when the source gives a chapter's pages as one list, so asking costs no
  /// more than one call per chapter; null when it would be one request per page.
  Future<Uri?> listedPageUrl(Gallery g, int index) async => null;

  /// Names the code that finds and fetches pages, so one kept from before it changed is fetched
  /// again; null when that never changes by itself.
  String? get codeId => null;

  /// Some sites scramble their pages; this undoes it.
  Future<Uint8List> fixPage(Uri url, Uint8List bytes) async => bytes;

  /// The size [fixPage] gives the page at [url], from the [start] of its file; null when that
  /// doesn't say.
  Future<PageSize?> pageSize(Uri url, Uint8List start) async => imageSize(start);

  /// [folder] is empty when the user didn't pick one.
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) =>
      throw SourceException(tr('{site} favorites are read-only in this app', {'site': name}));
  Uri webUrl(Gallery g);

  /// count 0 means unknown.
  Future<List<({Tag tag, int count})>> suggest(String q) async => const [];

  /// A stub if [text] is a link or code for this source.
  Gallery? parseLink(String text);

  /// Whether [updated] works, so checking for new chapters can skip titles that didn't change.
  Future<bool> get listsUpdates async => false;

  /// The site's titles updated since about [since], newest first, a page at a time.
  Future<UpdatedPage> updated(DateTime since, {String? cursor}) async => (items: const <({String id, DateTime? updated})>[], next: null);
}

/// Installed sources that list [g] under the same id ([Source.alsoOn]).
List<Source> elsewhere(Gallery g, Map<String, Source> sources) => [
      for (final id in sources[g.source]?.alsoOn ?? const <String>[])
        if (id != g.source) ?sources[id],
    ];

Gallery galleryOn(Gallery g, Source to) => Gallery.fromJson({...g.toJson(), 'source': to.id, 'url': ''});
