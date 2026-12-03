import 'dart:convert';

class Tag {
  final String ns, name;
  const Tag(this.ns, this.name);

  /// Parses `ns:name`; a bare name gets the namespace `tag`.
  factory Tag.parse(String s) {
    final i = s.indexOf(':');
    return i < 0
        ? Tag('tag', s.trim())
        : Tag(s.substring(0, i).trim(), s.substring(i + 1).trim());
  }

  String get key => '$ns:$name';

  @override
  bool operator ==(Object other) => other is Tag && other.key == key;
  @override
  int get hashCode => key.hashCode;
  @override
  String toString() => key;
}

class Gallery {
  final String source;

  /// Source-specific id. Some sites need `id/token`; [shortId] is the first part.
  final String id;
  String title, titleAlt, category, uploader, thumb;

  /// The work's page on its site; empty when unknown.
  String url;
  int pages, favorites;
  double rating;
  DateTime? posted;
  List<Tag> tags;

  /// Marked by the *account* blacklist on the site (not by this app).
  bool accountBlacklisted;

  Gallery({
    required this.source,
    required this.id,
    required this.title,
    this.titleAlt = '',
    this.category = '',
    this.uploader = '',
    this.thumb = '',
    this.url = '',
    this.pages = 0,
    this.favorites = 0,
    this.rating = 0,
    this.posted,
    List<Tag>? tags,
    this.accountBlacklisted = false,
  }) : tags = tags ?? [];

  String get key => '$source:$id';
  String get shortId => id.split('/').first;

  List<String> tagsIn(String ns) =>
      [for (final t in tags) if (t.ns == ns) t.name];
  String get language => tagsIn('language')
      .where((l) => l != 'translated' && l != 'rewrite')
      .join(', ');

  Map<String, dynamic> toJson() => {
        'source': source,
        'id': id,
        'title': title,
        'titleAlt': titleAlt,
        'category': category,
        'uploader': uploader,
        'thumb': thumb,
        if (url.isNotEmpty) 'url': url,
        'pages': pages,
        'favorites': favorites,
        'rating': rating,
        'posted': posted?.toIso8601String(),
        'tags': [for (final t in tags) t.key],
      };

  factory Gallery.fromJson(Map<String, dynamic> j) => Gallery(
        source: j['source'] as String? ?? 'local',
        id: '${j['id'] ?? ''}',
        title: j['title'] as String? ?? '',
        titleAlt: j['titleAlt'] as String? ?? '',
        category: j['category'] as String? ?? '',
        uploader: j['uploader'] as String? ?? '',
        thumb: j['thumb'] as String? ?? '',
        url: j['url'] as String? ?? '',
        pages: (j['pages'] as num?)?.toInt() ?? 0,
        favorites: (j['favorites'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
        posted: DateTime.tryParse('${j['posted']}'),
        tags: [for (final t in (j['tags'] as List? ?? [])) Tag.parse('$t')],
      );

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());
}
