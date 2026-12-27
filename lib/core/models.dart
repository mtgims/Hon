import 'dart:convert';

import 'l10n.dart';

class Tag {
  final String ns, name;
  const Tag(this.ns, this.name);

  /// `ns:name`; a bare name gets the namespace `tag`.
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

class Chapter {
  final String id, title;
  final double? number;
  final DateTime? posted;
  final int pages; // 0 until opened
  final String language; // like "en"; empty when the site doesn't say
  final List<String> groups; // translators or uploaders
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

  static Chapter? fromJson(Object? j, [ChapterRepeats? repeats]) {
    if (j is! Map || j['id'] == null || '${j['id']}'.isEmpty) return null;
    final language = j['language'] is String ? j['language'] as String : '';
    final groups = [for (final g in j['groups'] is List ? j['groups'] as List : const []) if (g is String) g];
    return Chapter(
      id: '${j['id']}',
      title: j['title'] is String ? j['title'] as String : '',
      number: (j['number'] as num?)?.toDouble(),
      posted: j['posted'] == null ? null : DateTime.tryParse('${j['posted']}'),
      pages: (j['pages'] as num?)?.toInt() ?? 0,
      language: repeats?.language(language) ?? language,
      groups: repeats?.groups(groups) ?? groups,
    );
  }

  /// "Chapter 3", or the source's title for it.
  String get label {
    final n = number == null ? '' : number! == number!.roundToDouble() ? '${number!.toInt()}' : '$number';
    if (title.trim().isNotEmpty) return title.trim();
    return tr('Chapter {n}', {'n': n.isEmpty ? id : n});
  }
}

/// The languages and group lists already read in one series' chapters. Most of its chapters have the
/// same ones, so they hold one copy instead of one each.
class ChapterRepeats {
  final _languages = <String, String>{};
  final _groups = <String, List<String>>{};

  String language(String l) => _languages[l] ??= l;
  List<String> groups(List<String> g) => g.isEmpty ? const [] : _groups[g.join('\n')] ??= List.unmodifiable(g);
}

List<Chapter> _chaptersFrom(List<Object?> list) {
  final repeats = ChapterRepeats();
  return [for (final c in list) ?Chapter.fromJson(c, repeats)];
}

/// [g]'s JSON, encoded once: the library and history save thousands of them, and a gallery
/// isn't changed after it's stored there (changes replace it).
String encodedGallery(Gallery g) => _encoded[g] ??= jsonEncode(g.toJson());

final _encoded = Expando<String>();

/// Another name a title goes by, with its language code when the source gives one (`es-la`,
/// `ko-ro` for a romanized Korean name).
class AltName {
  final String title, lang;
  const AltName(this.title, [this.lang = '']);
}

class Gallery {
  final String source;

  /// Source-specific. Some sites need `id/token`; [shortId] is the first part.
  final String id;
  String title, titleAlt, category, uploader, thumb;

  /// The same picture as [thumb] but larger, for where it's drawn large; empty when the source
  /// gives none.
  String cover;

  /// Every other name the source lists, for finding the title elsewhere; [titleAlt] is the one
  /// shown.
  List<AltName> names;

  /// Empty when unknown.
  String url;

  /// The site's synopsis, plain text.
  String description;
  int pages, favorites;
  double rating;
  DateTime? posted;
  List<Tag> tags;

  /// Set by the site's account blacklist, not by Hon.
  bool accountBlacklisted;

  /// `series` or `gallery`.
  String kind;

  /// The catalogue title it was added as (`mangabaka:613566`); empty otherwise.
  String catalogue;

  /// In reading order, as the source lists them.
  List<Chapter> chapters;

  /// Set when this is one chapter of series [id]: the other fields are the series', [pages] the
  /// chapter's.
  final String chapter;
  String chapterTitle;
  double? chapterNumber;

  Gallery({
    required this.source,
    required this.id,
    required this.title,
    this.titleAlt = '',
    this.category = '',
    this.uploader = '',
    this.thumb = '',
    this.cover = '',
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
    List<AltName>? names,
    this.catalogue = '',
  })  : names = names ?? const [],
        tags = tags ?? [],
        chapters = chapters ?? [];

  /// Chapters get their own key, so progress, downloads and the library keep them apart.
  // Built once: a long series' page looks up hundreds of chapter keys several times per frame.
  late final String key = chapter.isEmpty ? seriesKey : '$seriesKey#$chapter';

  late final String seriesKey = '$source:$id';
  bool get isSeries => kind == 'series';

  /// Ready to read or download.
  Gallery chapterOf(Chapter c) => Gallery(
        source: source,
        id: id,
        title: title,
        titleAlt: titleAlt,
        category: category,
        uploader: uploader,
        thumb: thumb,
        cover: cover,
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
        catalogue: catalogue,
      );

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
        if (cover.isNotEmpty) 'cover': cover,
        if (url.isNotEmpty) 'url': url,
        if (description.isNotEmpty) 'description': description,
        'pages': pages,
        'favorites': favorites,
        'rating': rating,
        'posted': posted?.toIso8601String(),
        'tags': [for (final t in tags) t.key],
        if (isSeries) 'kind': kind,
        if (chapters.isNotEmpty) 'chapters': [for (final c in chapters) c.toJson()],
        if (catalogue.isNotEmpty) 'catalogue': catalogue,
        if (chapter.isNotEmpty) ...{
          'chapter': chapter,
          'chapterTitle': chapterTitle,
          if (chapterNumber != null) 'chapterNumber': chapterNumber,
        },
      };

  /// An info.json from disk, which may come from another tool: null when it isn't JSON or any of
  /// its fields has the wrong type.
  static Gallery? decode(String json) {
    try {
      return Gallery.fromJson((jsonDecode(json) as Map).cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  /// A saved chapter's info.json repeats its series' tags and description, so the download
  /// stands on its own. In memory it holds the series' copy instead of its own.
  void shareWith(Gallery series) {
    final theirs = series.tags;
    if (!identical(tags, theirs) && tags.length == theirs.length) {
      var same = true;
      for (var i = 0; same && i < tags.length; i++) {
        same = tags[i] == theirs[i];
      }
      if (same) tags = theirs;
    }
    if (description == series.description) description = series.description;
  }


  factory Gallery.fromJson(Map<String, dynamic> j) => Gallery(
        source: j['source'] as String? ?? 'local',
        id: '${j['id'] ?? ''}',
        title: j['title'] as String? ?? '',
        titleAlt: j['titleAlt'] as String? ?? '',
        category: j['category'] as String? ?? '',
        uploader: j['uploader'] as String? ?? '',
        thumb: j['thumb'] as String? ?? '',
        cover: j['cover'] is String ? j['cover'] as String : '',
        url: j['url'] as String? ?? '',
        description: j['description'] is String ? j['description'] as String : '',
        pages: (j['pages'] as num?)?.toInt() ?? 0,
        favorites: (j['favorites'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
        posted: DateTime.tryParse('${j['posted']}'),
        tags: [for (final t in (j['tags'] as List? ?? [])) Tag.parse('$t')],
        kind: j['kind'] == 'series' ? 'series' : 'gallery',
        chapters: _chaptersFrom(j['chapters'] as List? ?? const []),
        chapter: j['chapter'] is String ? j['chapter'] as String : '',
        chapterTitle: j['chapterTitle'] is String ? j['chapterTitle'] as String : '',
        chapterNumber: (j['chapterNumber'] as num?)?.toDouble(),
        catalogue: j['catalogue'] is String ? j['catalogue'] as String : '',
      );

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());
}
