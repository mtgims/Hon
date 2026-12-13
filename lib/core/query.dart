import 'dart:convert';

import 'models.dart';

/// Source-independent, as saved, pinned or exported.
class SearchQuery {
  String text;
  List<String> include, exclude; // "ns:name" or bare "name"
  String sort, feed; // keys of the source's `sorts` and `feeds`; empty = default
  int minPages, maxPages;

  /// The source's own filters by key. Missing means the user's or the source's default.
  Map<String, Object?> filters;

  SearchQuery({
    this.text = '',
    List<String>? include,
    List<String>? exclude,
    this.sort = '',
    this.feed = '',
    this.minPages = 0,
    this.maxPages = 0,
    Map<String, Object?>? filters,
  })  : include = include ?? [],
        exclude = exclude ?? [],
        filters = filters ?? {};

  Map<String, dynamic> toJson() => {
        'text': text,
        'include': include,
        'exclude': exclude,
        'sort': sort,
        'feed': feed,
        'minPages': minPages,
        'maxPages': maxPages,
        if (filters.isNotEmpty) 'filters': filters,
      };

  factory SearchQuery.fromJson(Map j) => SearchQuery(
        text: j['text'] as String? ?? '',
        include: [...(j['include'] as List? ?? []).cast<String>()],
        exclude: [...(j['exclude'] as List? ?? []).cast<String>()],
        sort: j['sort'] as String? ?? '',
        feed: j['feed'] as String? ?? '',
        minPages: (j['minPages'] as num?)?.toInt() ?? 0,
        maxPages: (j['maxPages'] as num?)?.toInt() ?? 0,
        filters: j['filters'] is Map ? (jsonDecode(jsonEncode(j['filters'])) as Map).cast() : null,
      );

  SearchQuery copy() => SearchQuery.fromJson(toJson());
}

bool inPageRange(Gallery g, SearchQuery q) =>
    g.pages == 0 ||
    ((q.minPages == 0 || g.pages >= q.minPages) &&
        (q.maxPages == 0 || g.pages <= q.maxPages));

/// `a "b c" -tag:"x y" -"z"`, keeping quoted runs together.
List<String> splitTerms(String s) => [
      for (final m in RegExp(r'(?:[^\s"]|"[^"]*")+').allMatches(s))
        m.group(0)!.replaceAll('"', '')
    ];

/// Same syntax, run locally against the library.
bool matchesLocal(Gallery g, String query) {
  for (var term in _terms(query)) {
    final neg = term.startsWith('-') && term.length > 1;
    if (neg) term = term.substring(1);
    if (term.isEmpty) continue;
    final i = term.indexOf(':');
    bool hit;
    if (i > 0) {
      final ns = term.substring(0, i), v = term.substring(i + 1);
      hit = switch (ns) {
        'pages' => _num(g.pages, v),
        'rating' => _num(g.rating, v),
        'source' => g.source == v,
        'uploader' => g.uploader.toLowerCase().contains(v),
        'category' => g.category.toLowerCase().contains(v) ||
            g.tagsIn('category').any((c) => c.contains(v)),
        'title' => _title(g, v),
        _ => g.tags.any((t) =>
            (ns == 'tag' || t.ns == ns) && t.name.toLowerCase().contains(v)),
      };
    } else {
      hit = _title(g, term) ||
          _tagNames(g).any((t) => t.contains(term));
    }
    if (hit == neg) return false;
  }
  return true;
}

// The library filters every title per keystroke: the query is split once, and each title's
// text lowered once while it stays the same.
var _lastQuery = ('', const <String>[]);
List<String> _terms(String query) =>
    (_lastQuery.$1 == query ? _lastQuery : _lastQuery = (query, splitTerms(query.toLowerCase()))).$2;

final _lowTitles = Expando<(String, String, String, String)>();
final _lowTags = Expando<(List<Tag>, int, List<String>)>();

/// How often a title was lowered, for tests.
int titlesLowered = 0;

(String, String, String, String) _low(Gallery g) {
  final low = _lowTitles[g];
  if (low != null && identical(low.$1, g.title) && identical(low.$2, g.titleAlt)) return low;
  titlesLowered++;
  return _lowTitles[g] = (g.title, g.titleAlt, g.title.toLowerCase(), g.titleAlt.toLowerCase());
}

/// The title in lower case, kept with the gallery.
String lowTitle(Gallery g) => _low(g).$3;

bool _title(Gallery g, String v) {
  final low = _low(g);
  return low.$3.contains(v) || low.$4.contains(v);
}

List<String> _tagNames(Gallery g) {
  var low = _lowTags[g];
  if (low == null || !identical(low.$1, g.tags) || low.$2 != g.tags.length) {
    low = _lowTags[g] = (g.tags, g.tags.length, [for (final t in g.tags) t.name.toLowerCase()]);
  }
  return low.$3;
}

bool _num(num a, String expr) => compareNum(a, expr) ?? false;

/// `>=20`, `<5`, `=10` or `10`. Null when [expr] isn't numeric.
bool? compareNum(num a, String expr) {
  final m = RegExp(r'^\s*(>=|<=|>|<|=)?\s*(\d+(?:\.\d+)?)\s*$').firstMatch(expr);
  if (m == null) return null;
  final b = num.parse(m.group(2)!);
  return switch (m.group(1)) {
    '>=' => a >= b,
    '<=' => a <= b,
    '>' => a > b,
    '<' => a < b,
    _ => a == b,
  };
}
