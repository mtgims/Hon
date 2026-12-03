import 'dart:convert';

import 'models.dart';

/// A source-independent search, as saved, pinned or exported.
class SearchQuery {
  String text;
  List<String> include, exclude; // "ns:name" or bare "name"
  String sort, feed; // keys of the source's `sorts` and `feeds`; empty = its default
  int minPages, maxPages;

  /// Values for the source's own filters, by key. Missing = the user's or the source's default.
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

/// Splits `a "b c" -tag:"x y" -"z"` into terms, keeping quoted runs together.
List<String> splitTerms(String s) => [
      for (final m in RegExp(r'(?:[^\s"]|"[^"]*")+').allMatches(s))
        m.group(0)!.replaceAll('"', '')
    ];

/// Same syntax, evaluated locally against the downloaded library.
bool matchesLocal(Gallery g, String query) {
  for (var term in splitTerms(query.toLowerCase())) {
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
          g.tags.any((t) => t.name.toLowerCase().contains(term));
    }
    if (hit == neg) return false;
  }
  return true;
}

bool _title(Gallery g, String v) =>
    g.title.toLowerCase().contains(v) || g.titleAlt.toLowerCase().contains(v);

bool _num(num a, String expr) => compareNum(a, expr) ?? false;

/// Evaluates `>=20`, `<5`, `=10` or `10`. Null when [expr] is not numeric.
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
