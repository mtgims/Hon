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

/// One chapter of a series, as its source lists it.
class Chapter {
  final String id, title;
  final double? number;
  final DateTime? posted;
  final int pages; // 0 = not known until it is opened
  final String language; // a code like "en"; empty when the site doesn't say
  final List<String> groups; // who translated or uploaded it (scanlators)
  const Chapter({required this.id, required this.title, this.number, this.posted, this.pages = 0, this.language = '', this.groups = const []});

  Chapter withPages(int pages) =>
      Chapter(id: id, title: title, number: number, posted: posted, pages: pages, language: language, groups: groups);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        if (number != null) 'number': number,
        if (posted != null) 'posted': posted!.toIso8601String(),
        if (pages > 0) 'pages': pages,
        if (language.isNotEmpty) 'language': language,
        if (groups.isNotEmpty) 'groups': groups,
      };

  static Chapter? fromJson(Object? j) {
    if (j is! Map || j['id'] == null || '${j['id']}'.isEmpty) return null;
    return Chapter(
      id: '${j['id']}',
      title: j['title'] is String ? j['title'] as String : '',
      number: (j['number'] as num?)?.toDouble(),
      posted: j['posted'] == null ? null : DateTime.tryParse('${j['posted']}'),
      pages: (j['pages'] as num?)?.toInt() ?? 0,
      language: j['language'] is String ? j['language'] as String : '',
      groups: [for (final g in j['groups'] is List ? j['groups'] as List : const []) if (g is String) g],
    );
  }

  /// "Chapter 3", or the title when the source gave one.
  String get label {
    final n = number == null ? '' : number! == number!.roundToDouble() ? '${number!.toInt()}' : '$number';
    if (title.trim().isNotEmpty) return title.trim();
    return n.isEmpty ? 'Chapter $id' : 'Chapter $n';
  }
}

class Gallery {
  final String source;

  /// Source-specific id. Some sites need `id/token`; [shortId] is the first part.
  final String id;
  String title, titleAlt, category, uploader, thumb;

  /// The work's page on its site; empty when unknown.
  String url;

  /// What the site says about the work (a synopsis); plain text.
  String description;
  int pages, favorites;
  double rating;
  DateTime? posted;
  List<Tag> tags;

  /// Marked by the *account* blacklist on the site (not by this app).
  bool accountBlacklisted;

  /// 'series' for a work made of chapters, else 'gallery'.
  String kind;

  /// A series' chapters, in reading order (as the source lists them).
  List<Chapter> chapters;

  /// Set when this is one chapter of the series [id]: the gallery's other fields are the
  /// series', [pages] the chapter's.
  String chapter, chapterTitle;
  double? chapterNumber;

  Gallery({
    required this.source,
    required this.id,
    required this.title,
    this.titleAlt = '',
    this.category = '',
    this.uploader = '',
    this.thumb = '',
    this.url = '',
    this.description = '',
    this.pages = 0,
    this.favorites = 0,
    this.rating = 0,
    this.posted,
    List<Tag>? tags,
    this.accountBlacklisted = false,
    this.kind = 'gallery',
    List<Chapter>? chapters,
    this.chapter = '',
    this.chapterTitle = '',
    this.chapterNumber,
  })  : tags = tags ?? [],
        chapters = chapters ?? [];

  /// One chapter has its own key, so progress, downloads and the library keep it apart.
  String get key => chapter.isEmpty ? '$source:$id' : '$source:$id#$chapter';

  /// The series this chapter belongs to, or this gallery's own key.
  String get seriesKey => '$source:$id';
  bool get isSeries => kind == 'series';

  /// The series as [c]'s chapter, ready to read or download.
  Gallery chapterOf(Chapter c) => Gallery(
        source: source,
        id: id,
        title: title,
        titleAlt: titleAlt,
        category: category,
        uploader: uploader,
        thumb: thumb,
        url: url,
        description: description,
        pages: c.pages,
        favorites: favorites,
        rating: rating,
        posted: c.posted ?? posted,
        tags: [...tags],
        accountBlacklisted: accountBlacklisted,
        chapter: c.id,
        chapterTitle: c.label,
        chapterNumber: c.number,
      );

  /// A chapter's series, without the chapter.
  Gallery get series => Gallery.fromJson({
        ...toJson(),
        'kind': 'series',
        'pages': 0,
        'chapter': null,
        'chapterTitle': null,
        'chapterNumber': null,
      });

  Chapter get asChapter => Chapter(id: chapter, title: chapterTitle, number: chapterNumber, posted: posted, pages: pages);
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
        if (description.isNotEmpty) 'description': description,
        'pages': pages,
        'favorites': favorites,
        'rating': rating,
        'posted': posted?.toIso8601String(),
        'tags': [for (final t in tags) t.key],
        if (isSeries) 'kind': kind,
        if (chapters.isNotEmpty) 'chapters': [for (final c in chapters) c.toJson()],
        if (chapter.isNotEmpty) ...{
          'chapter': chapter,
          'chapterTitle': chapterTitle,
          if (chapterNumber != null) 'chapterNumber': chapterNumber,
        },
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
        description: j['description'] is String ? j['description'] as String : '',
        pages: (j['pages'] as num?)?.toInt() ?? 0,
        favorites: (j['favorites'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
        posted: DateTime.tryParse('${j['posted']}'),
        tags: [for (final t in (j['tags'] as List? ?? [])) Tag.parse('$t')],
        kind: j['kind'] == 'series' ? 'series' : 'gallery',
        chapters: [for (final c in (j['chapters'] as List? ?? [])) ?Chapter.fromJson(c)],
        chapter: j['chapter'] is String ? j['chapter'] as String : '',
        chapterTitle: j['chapterTitle'] is String ? j['chapterTitle'] as String : '',
        chapterNumber: (j['chapterNumber'] as num?)?.toDouble(),
      );

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());
}
