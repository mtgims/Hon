import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'models.dart';
import 'net.dart';
import 'work.dart';

/// The source id catalogue titles carry, so the user's rules can name it.
const catalogueSource = 'catalogue';

/// What MangaBaka's API says Hon is, as MangaUpdates asks every client to.
/// Where MangaBaka's credit leads.
final mangaBakaSite = Uri.parse('https://mangabaka.org');

const catalogueAgent = 'Hon (+https://github.com/mtgims/Hon)';

enum CatalogueSort {
  trendingWeek('trending_7d'),
  trendingMonth('trending_30d'),
  popular('popularity_asc'),
  topRated('score_desc'),
  latestUpdates(''),
  newSeries('published_start_date_desc'),
  az('name_asc'),

  /// Best match for the words searched first: MangaBaka's order when no `sort_by` is sent.
  relevance('');

  const CatalogueSort(this.api);

  /// MangaBaka's `sort_by`; empty for the one that comes from MangaUpdates' releases, and for
  /// MangaBaka's own order.
  final String api;
}

/// Manga, manhwa and manhua; MangaBaka also lists novels and others, which Hon doesn't read.
const catalogueTypes = ['manga', 'manhwa', 'manhua'];
const catalogueStatuses = ['releasing', 'completed', 'hiatus', 'cancelled', 'upcoming'];
const catalogueRatings = ['safe', 'suggestive', 'erotica', 'pornographic'];
const catalogueGenres = [
  'action', 'adult', 'adventure', 'avant_garde', 'award_winning', 'boys_love', 'comedy', 'doujinshi', 'drama', 'ecchi',
  'erotica', 'fantasy', 'gender_bender', 'girls_love', 'gourmet', 'harem', 'hentai', 'historical', 'horror', 'josei',
  'lolicon', 'mahou_shoujo', 'martial_arts', 'mature', 'mecha', 'music', 'mystery', 'psychological', 'romance',
  'school_life', 'sci-fi', 'seinen', 'shotacon', 'shoujo', 'shoujo_ai', 'shounen', 'shounen_ai', 'slice_of_life', 'smut',
  'sports', 'supernatural', 'suspense', 'thriller', 'tragedy', 'yaoi', 'yuri',
];

/// One view of the catalogue: a sort and what narrows it. Empty sets narrow nothing.
class CatalogueQuery {
  const CatalogueQuery({
    this.sort = CatalogueSort.trendingWeek,
    this.text = '',
    this.types = const {},
    this.genres = const {},
    this.genresNot = const {},
    this.tags = const {},
    this.statuses = const {},
    this.ratings = const {},
    this.languages = const {},
    this.authors = const {},
    this.yearFrom,
    this.yearTo,
  });

  final CatalogueSort sort;
  final String text;
  final Set<String> types, genres, genresNot, tags, statuses, ratings, languages, authors;
  final int? yearFrom, yearTo;

  CatalogueQuery copyWith({
    CatalogueSort? sort,
    String? text,
    Set<String>? types,
    Set<String>? genres,
    Set<String>? genresNot,
    Set<String>? tags,
    Set<String>? statuses,
    Set<String>? ratings,
    Set<String>? languages,
    Set<String>? authors,
    int? Function()? yearFrom,
    int? Function()? yearTo,
  }) =>
      CatalogueQuery(
        sort: sort ?? this.sort,
        text: text ?? this.text,
        types: types ?? this.types,
        genres: genres ?? this.genres,
        genresNot: genresNot ?? this.genresNot,
        tags: tags ?? this.tags,
        statuses: statuses ?? this.statuses,
        ratings: ratings ?? this.ratings,
        languages: languages ?? this.languages,
        authors: authors ?? this.authors,
        yearFrom: yearFrom == null ? this.yearFrom : yearFrom(),
        yearTo: yearTo == null ? this.yearTo : yearTo(),
      );

  /// How many filters narrow it, for the filter button's badge.
  int get narrowing =>
      (types.isEmpty ? 0 : 1) +
      genres.length +
      genresNot.length +
      tags.length +
      (statuses.isEmpty ? 0 : 1) +
      (ratings.isEmpty ? 0 : 1) +
      (languages.isEmpty ? 0 : 1) +
      authors.length +
      (yearFrom == null && yearTo == null ? 0 : 1);

  /// MangaBaka's search address for [page] (from 1) of [size].
  Uri searchUri(Uri base, int page, int size, {DateTime? today}) {
    final q = <String, List<String>>{
      if (sort.api.isNotEmpty) 'sort_by': [sort.api],
      if (text.trim().isNotEmpty) 'q': [text.trim()],
      'type': [...(types.isEmpty ? catalogueTypes : types)],
      if (genres.isNotEmpty) 'genre': [...genres],
      if (genresNot.isNotEmpty) 'genre_not': [...genresNot],
      if (tags.isNotEmpty) 'tag': [...tags],
      if (statuses.isNotEmpty) 'status': [...statuses],
      if (ratings.isNotEmpty) 'content_rating': [...ratings],
      if (languages.isNotEmpty) 'available_language': [...languages],
      if (authors.isNotEmpty) 'staff': [authors.first],
      if (yearFrom != null) 'year_lower': ['$yearFrom'],
      if (yearTo != null) 'year_upper': ['$yearTo'],
      // Series announced for later aren't new yet.
      if (sort == CatalogueSort.newSeries) 'published_start_date_upper': [_day(today ?? DateTime.now())],
      'page': ['$page'],
      'limit': ['$size'],
    };
    return base.replace(path: '${base.path}/v1/series/search', queryParameters: q);
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Whether [t] is in this view, for lists MangaBaka doesn't sort (Latest updates).
  bool accepts(CatalogueTitle t) {
    if (!(types.isEmpty ? catalogueTypes : types).contains(t.type)) return false;
    if (genres.isNotEmpty && !genres.every(t.genres.contains)) return false;
    if (genresNot.any(t.genres.contains)) return false;
    if (tags.isNotEmpty && !tags.every((x) => t.tags.any((y) => y.toLowerCase() == x.toLowerCase()))) return false;
    if (statuses.isNotEmpty && !statuses.contains(t.status)) return false;
    if (ratings.isNotEmpty && !ratings.contains(t.contentRating)) return false;
    if (authors.isNotEmpty &&
        !authors.every((a) => [...t.authors, ...t.artists].any((x) => x.toLowerCase() == a.toLowerCase()))) {
      return false;
    }
    if (yearFrom != null && (t.year == null || t.year! < yearFrom!)) return false;
    if (yearTo != null && (t.year == null || t.year! > yearTo!)) return false;
    // MangaBaka's search knows which languages a title is out in; its titles don't say.
    if (languages.isNotEmpty) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'sort': sort.name,
        if (text.isNotEmpty) 'text': text,
        if (types.isNotEmpty) 'types': [...types],
        if (genres.isNotEmpty) 'genres': [...genres],
        if (genresNot.isNotEmpty) 'genresNot': [...genresNot],
        if (tags.isNotEmpty) 'tags': [...tags],
        if (statuses.isNotEmpty) 'statuses': [...statuses],
        if (ratings.isNotEmpty) 'ratings': [...ratings],
        if (languages.isNotEmpty) 'languages': [...languages],
        if (authors.isNotEmpty) 'authors': [...authors],
        'yearFrom': ?yearFrom,
        'yearTo': ?yearTo,
      };

  factory CatalogueQuery.fromJson(Map j) {
    Set<String> set(String k) => {...?(j[k] as List?)?.whereType<String>()};
    int? year(String k) => (j[k] as num?)?.toInt();
    return CatalogueQuery(
      sort: CatalogueSort.values.where((s) => s.name == j['sort']).firstOrNull ?? CatalogueSort.trendingWeek,
      text: j['text'] is String ? j['text'] as String : '',
      types: set('types'),
      genres: set('genres'),
      genresNot: set('genresNot'),
      tags: set('tags'),
      statuses: set('statuses'),
      ratings: set('ratings'),
      languages: set('languages'),
      authors: set('authors'),
      yearFrom: year('yearFrom'),
      yearTo: year('yearTo'),
    );
  }

  @override
  bool operator ==(Object other) => other is CatalogueQuery && jsonEncode(other.toJson()) == jsonEncode(toJson());
  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// A tab of the catalogue. An empty [name] shows the sort's own.
class CatalogueTab {
  const CatalogueTab(this.name, this.query);
  final String name;
  final CatalogueQuery query;

  Map<String, dynamic> toJson() => {'name': name, 'query': query.toJson()};
  factory CatalogueTab.fromJson(Map j) =>
      CatalogueTab(j['name'] is String ? j['name'] as String : '', CatalogueQuery.fromJson(j['query'] is Map ? j['query'] as Map : const {}));
}

const defaultCatalogueTabs = [
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.trendingWeek)),
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.trendingMonth)),
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.popular)),
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.topRated)),
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.latestUpdates)),
  CatalogueTab('', CatalogueQuery(sort: CatalogueSort.newSeries)),
];

/// One title in the catalogue. Plain data, so it crosses isolates and goes into the cache as it is.
class CatalogueTitle {
  CatalogueTitle({
    required this.id,
    required this.title,
    this.english = '',
    this.names = const [],
    this.cover = '',
    this.coverWidth = 0,
    this.coverHeight = 0,
    this.type = '',
    this.status = '',
    this.year,
    this.contentRating = '',
    this.genres = const [],
    this.tags = const [],
    this.authors = const [],
    this.artists = const [],
    this.description = '',
    this.rating,
    this.chapters = '',
    this.mangaUpdates = '',
    this.url = '',
  });

  final int id;

  /// MangaBaka's main name, often the original romanized.
  final String title;

  /// Its English name, when it has one MangaBaka marks official or primary; empty when not, or
  /// when [title] already is one.
  final String english;

  /// Every name it goes by, the main one first, with its language (`ko-Latn` for a romanized
  /// Korean one).
  final List<AltName> names;

  /// MangaBaka's address with `{width}` and `{format}` left to fill in; empty when it has none.
  final String cover;
  final int coverWidth, coverHeight;
  final String type, status, contentRating, description, chapters, mangaUpdates, url;
  final int? year;
  final List<String> genres, tags, authors, artists;

  /// Out of 100.
  final double? rating;

  /// The key Hon keeps it by, in the library too.
  String get key => 'mangabaka:$id';

  /// Widths MangaBaka makes its covers in.
  static const coverWidths = [120, 180, 240, 280, 360, 480, 560, 720, 960];

  /// The cover at the smallest width that is at least [px] wide; JPEG, which every platform
  /// decodes in its own image code.
  String coverAt(int px) {
    if (cover.isEmpty) return '';
    final w = coverWidths.firstWhere((w) => w >= px, orElse: () => coverWidths.last);
    return cover.replaceAll('{width}', '$w').replaceAll('{format}', 'jpg');
  }

  /// As a series, for the user's rules (source [catalogueSource]): genres, tags, type, status and
  /// content rating as tags, authors and artists too.
  late final Gallery gallery = _gallery(withPeople: true);

  /// The same without authors, to look for copies by: sources write names in other scripts, and
  /// copies that both credit someone only match when the names share a word.
  late final Gallery seed = _gallery(withPeople: false);

  Gallery _gallery({required bool withPeople}) => Gallery(
        source: catalogueSource,
        id: '$id',
        title: english.isEmpty ? title : english,
        titleAlt: english.isEmpty ? '' : title,
        names: [for (final n in names) if (n.title != (english.isEmpty ? title : english)) n],
        thumb: coverAt(360),
        url: url,
        description: description,
        rating: (rating ?? 0) / 20,
        kind: 'series',
        tags: [
          for (final g in genres) Tag('genre', g.replaceAll('_', ' ')),
          for (final t in tags) Tag('tag', t),
          if (type.isNotEmpty) Tag('category', type),
          if (status.isNotEmpty) Tag('status', status),
          if (contentRating.isNotEmpty) Tag('rating', contentRating),
          if (withPeople) ...[
            for (final a in authors) Tag('author', a),
            for (final a in artists) Tag('artist', a),
          ],
        ],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        if (english.isNotEmpty) 'en': english,
        'names': [for (final n in names) [n.title, n.lang]],
        'cover': cover,
        'cw': coverWidth,
        'ch': coverHeight,
        'type': type,
        'status': status,
        'year': ?year,
        'cr': contentRating,
        'genres': genres,
        'tags': tags,
        'authors': authors,
        'artists': artists,
        'description': description,
        'rating': ?rating,
        'chapters': chapters,
        'mu': mangaUpdates,
        'url': url,
      };

  static CatalogueTitle? fromJson(Object? j) {
    if (j is! Map || j['id'] is! int || j['title'] is! String) return null;
    List<String> strings(String k) => [...?(j[k] as List?)?.whereType<String>()];
    String s(String k) => j[k] is String ? j[k] as String : '';
    return CatalogueTitle(
      id: j['id'] as int,
      title: j['title'] as String,
      english: s('en'),
      names: [
        for (final n in (j['names'] as List?) ?? const [])
          if (n is List && n.length == 2 && n[0] is String && n[1] is String) AltName(n[0] as String, n[1] as String),
      ],
      cover: s('cover'),
      coverWidth: (j['cw'] as num?)?.toInt() ?? 0,
      coverHeight: (j['ch'] as num?)?.toInt() ?? 0,
      type: s('type'),
      status: s('status'),
      year: (j['year'] as num?)?.toInt(),
      contentRating: s('cr'),
      genres: strings('genres'),
      tags: strings('tags'),
      authors: strings('authors'),
      artists: strings('artists'),
      description: s('description'),
      rating: (j['rating'] as num?)?.toDouble(),
      chapters: s('chapters'),
      mangaUpdates: s('mu'),
      url: s('url'),
    );
  }

  /// One series as MangaBaka's v1 API gives it; null when it isn't one, or was merged into
  /// another.
  static CatalogueTitle? fromMangaBaka(Object? j) {
    if (j is! Map || j['id'] is! int) return null;
    if (j['state'] is String && j['state'] != 'active') return null;
    String s(Object? v) => v is String ? v.trim() : '';
    List<String> strings(Object? v) => [for (final x in v is List ? v : const []) if (s(x) case final t when t.isNotEmpty) t];

    final main = s(j['title']);
    final names = <AltName>[];
    final seen = <String>{};
    // MangaBaka marks a romanized original `ko-Latn`; Hon's names, `ko-ro`.
    void add(String t, String lang) {
      if (t.isNotEmpty && seen.add(t.toLowerCase())) names.add(AltName(t, lang.endsWith('-Latn') ? '${lang.substring(0, lang.length - 5)}-ro' : lang));
    }

    add(main, '');
    final titles = [for (final t in j['titles'] is List ? j['titles'] as List : const []) if (t is Map) t];
    for (final t in titles) {
      add(s(t['title']), s(t['language']));
    }
    // Official before primary: other English names are often fans' translations.
    final en = [for (final t in titles) if (t['language'] == 'en' && s(t['title']).isNotEmpty) t];
    bool official(Map t) => t['traits'] is List && (t['traits'] as List).contains('official');
    bool primary(Map t) => t['is_primary'] == true;
    final english = en.any((t) => s(t['title']) == main)
        ? ''
        : s((en.where((t) => official(t) && primary(t)).firstOrNull ??
                en.where(official).firstOrNull ??
                en.where(primary).firstOrNull)?['title']);
    add(s(j['romanized_title']), '');
    add(s(j['native_title']), '');
    if (j['secondary_titles'] case final Map byLang) {
      for (final MapEntry(:key, :value) in byLang.entries) {
        for (final t in value is List ? value : const []) {
          if (t is Map) add(s(t['title']), key is String && key != 'unknown' ? key : '');
        }
      }
    }
    if (names.isEmpty) return null;

    final cover = j['cover'] is Map ? j['cover'] as Map : const {};
    final raw = cover['raw'];
    final source = j['source'] is Map ? j['source'] as Map : const {};
    final mu = source['manga_updates'] is Map ? (source['manga_updates'] as Map)['id'] : null;
    final chapters = j['total_chapters'];
    return CatalogueTitle(
      id: j['id'] as int,
      title: names.first.title,
      english: english,
      names: names,
      cover: s(cover['url_template']),
      coverWidth: ((raw is Map ? raw['width'] : cover['width']) as num?)?.toInt() ?? 0,
      coverHeight: ((raw is Map ? raw['height'] : cover['height']) as num?)?.toInt() ?? 0,
      type: s(j['type']),
      status: s(j['status']),
      year: (j['year'] as num?)?.toInt() ?? int.tryParse(s((j['published'] as Map?)?['start_date']).split('-').first),
      contentRating: s(j['content_rating']),
      genres: strings(j['genres']),
      tags: strings(j['tags']),
      authors: strings(j['authors']),
      artists: strings(j['artists']),
      description: s(j['description']),
      rating: (j['rating'] as num?)?.toDouble(),
      chapters: chapters is num ? '$chapters' : s(chapters),
      mangaUpdates: mu is String ? mu : '',
      url: s(j['canonical_url']),
    );
  }
}

/// One page of the catalogue: its titles, whether more come after it, and how many there are in
/// all when the site says.
class CataloguePage {
  const CataloguePage(this.items, {this.more = false, this.total});
  final List<CatalogueTitle> items;
  final bool more;
  final int? total;
}

/// Where catalogue titles come from.
abstract interface class Catalogue {
  /// How far down one view goes: the site's own limit.
  int get depth;

  /// [page] counts from 1.
  Future<CataloguePage> page(CatalogueQuery q, int page, {Stop? stop});
  Future<CatalogueTitle?> title(int id, {Stop? stop});
  Future<List<CatalogueTitle>> similar(int id, {Stop? stop});

  /// The title MangaUpdates knows by [id] (base 36, as MangaBaka writes it).
  Future<CatalogueTitle?> byMangaUpdates(String id, {Stop? stop});

  /// MangaUpdates' newest releases: the series' ids, newest first, each once per page.
  Future<({List<String> ids, bool more})> releases(int page, {Stop? stop});
}

/// What a request gets: the body of a 200, or an error.
typedef CatalogueFetch = Future<Uint8List> Function(Uri uri, {Object? jsonBody});

/// [Net] with [catalogueAgent] and a short limit on what one answer may be.
CatalogueFetch netFetch(Net net) => (uri, {jsonBody}) async {
      final r = await net.send(jsonBody == null ? 'GET' : 'POST', uri,
          jsonBody: jsonBody, headers: const {'user-agent': catalogueAgent});
      if (r.status != 200) throw NetException('${uri.host}: ${whyStatus(r.status)}', r.status);
      if (r.bytes.length > _maxAnswer) throw NetException('${uri.host}: reply too large');
      return r.bytes;
    };

const _maxAnswer = 8 << 20;

/// Answers kept on disk for a day, in the cache folder: MangaBaka allows caching that's renewed
/// regularly, and a catalogue opened again shows what it showed at once.
class DayCache {
  DayCache(this.dir, {this.keep = const Duration(days: 1), DateTime Function()? now}) : _now = now ?? DateTime.now;
  final Directory? dir;
  final Duration keep;
  final DateTime Function() _now;

  File _file(String key) => File(p.join(dir!.path, sha1.convert(utf8.encode(key)).toString()));

  /// Answers on their way to disk.
  final _writing = <String, (DateTime, Uint8List)>{};

  /// What was kept for [key], when it's younger than [keep].
  Future<Uint8List?> get(String key) async {
    if (_writing[key] case (final at, final b) when _now().difference(at) <= keep) return b;
    if (dir == null) return null;
    final f = _file(key);
    try {
      final stat = await f.stat();
      if (stat.type == FileSystemEntityType.notFound || _now().difference(stat.modified) > keep) return null;
      return await f.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// Writes still going.
  final _pending = <Future<void>>{};

  /// Once every answer on its way to disk is written, or failed to be.
  Future<void> settled() => Future.wait([..._pending]);

  Future<void> put(String key, Uint8List bytes) {
    final f = _put(key, bytes);
    _pending.add(f);
    return f.whenComplete(() => _pending.remove(f));
  }

  Future<void> _put(String key, Uint8List bytes) async {
    if (dir == null) return;
    final entry = (_now(), bytes);
    _writing[key] = entry;
    try {
      await dir!.create(recursive: true);
      final f = _file(key), part = File('${f.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(f.path);
    } on FileSystemException {
      // A cache: what isn't kept is asked for again.
    } finally {
      if (identical(_writing[key], entry)) _writing.remove(key);
    }
  }

  /// Drops what is older than [keep].
  Future<void> trim() async {
    if (dir == null || !await dir!.exists()) return;
    try {
      await for (final e in dir!.list()) {
        if (e is File && _now().difference((await e.stat()).modified) > keep) await e.delete();
      }
    } on FileSystemException {
      // Trimmed again next start.
    }
  }
}

/// MangaBaka, with Latest updates from MangaUpdates' releases.
class MangaBaka implements Catalogue {
  MangaBaka(this._fetch,
      {DayCache? cache,
      this.away = true,
      Uri? api,
      Uri? releasesApi,
      DateTime Function()? now})
      : _cache = cache ?? DayCache(null),
        api = api ?? Uri.parse('https://api.mangabaka.org'),
        releasesApi = releasesApi ?? Uri.parse('https://api.mangaupdates.com'),
        _now = now ?? DateTime.now;

  final CatalogueFetch _fetch;
  final DayCache _cache;
  final Uri api, releasesApi;
  final DateTime Function() _now;

  /// Off, answers are decoded on this isolate: widget tests' fake clock never lets another
  /// isolate answer.
  final bool away;

  static const pageSize = 50;

  /// MangaBaka's result window.
  @override
  int get depth => 12000;

  final _titles = Shared<int, CatalogueTitle?>(keep: const Duration(hours: 1));
  final _byMu = Shared<String, CatalogueTitle?>(keep: const Duration(hours: 1));

  Future<T> _get<T>(Uri uri, T Function(Uint8List bytes) parse, {Object? jsonBody, Stop? stop}) async {
    final key = jsonBody == null ? '$uri' : '$uri ${jsonEncode(jsonBody)}';
    final kept = await _cache.get(key);
    stop?.check();
    if (kept != null) {
      try {
        return await _parse(kept, parse);
      } on FormatException {
        // Damaged: asked for again.
      }
    }
    final bytes = await (stop?.step(_fetch(uri, jsonBody: jsonBody)) ?? _fetch(uri, jsonBody: jsonBody));
    final out = await _parse(bytes, parse);
    stop?.check();
    unawaited(_cache.put(key, bytes));
    return out;
  }

  Future<T> _parse<T>(Uint8List bytes, T Function(Uint8List) parse) => away ? Isolate.run(() => parse(bytes)) : Future.value(parse(bytes));

  @override
  Future<CataloguePage> page(CatalogueQuery q, int page, {Stop? stop}) {
    if (q.sort == CatalogueSort.latestUpdates) throw ArgumentError('Latest updates come from releases');
    return _get(q.searchUri(api, page, pageSize, today: _now()), _searchPage, stop: stop);
  }

  @override
  Future<CatalogueTitle?> title(int id, {Stop? stop}) => _titles.get(
      id, () => _get(api.replace(path: '${api.path}/v1/series/$id'), _oneSeries, stop: stop));

  @override
  Future<List<CatalogueTitle>> similar(int id, {Stop? stop}) => _get(
      api.replace(path: '${api.path}/v1/series/$id/similar', queryParameters: {'limit': '20'}), _similar, stop: stop);

  @override
  Future<CatalogueTitle?> byMangaUpdates(String id, {Stop? stop}) => _byMu.get(
      id,
      () => _get(api.replace(path: '${api.path}/v1/source/manga-updates/$id', queryParameters: {'with_series': 'true'}),
          _sourceLookup, stop: stop));

  @override
  Future<({List<String> ids, bool more})> releases(int page, {Stop? stop}) => _get(
      releasesApi.replace(path: '${releasesApi.path}/v1/releases/search'),
      _releases,
      jsonBody: {'orderby': 'time', 'asc': 'desc', 'perpage': 100, 'page': page, 'include_metadata': true},
      stop: stop);
}

Map _object(Uint8List bytes) {
  final j = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (j is! Map) throw const FormatException('Not an object');
  return j;
}

CataloguePage _searchPage(Uint8List bytes) {
  final j = _object(bytes);
  final data = j['data'];
  if (data is! List) throw const FormatException('No data');
  final pagination = j['pagination'] is Map ? j['pagination'] as Map : const {};
  return CataloguePage([for (final x in data) ?CatalogueTitle.fromMangaBaka(x)],
      more: pagination['next'] is String, total: (pagination['count'] as num?)?.toInt());
}

CatalogueTitle? _oneSeries(Uint8List bytes) => CatalogueTitle.fromMangaBaka(_object(bytes)['data']);

List<CatalogueTitle> _similar(Uint8List bytes) {
  final data = _object(bytes)['data'];
  return [for (final x in data is List ? data : const []) if (x is Map) ?CatalogueTitle.fromMangaBaka(x['series'])];
}

CatalogueTitle? _sourceLookup(Uint8List bytes) {
  final data = _object(bytes)['data'];
  final series = data is Map ? data['series'] : null;
  return series is List ? series.map(CatalogueTitle.fromMangaBaka).nonNulls.firstOrNull : null;
}

({List<String> ids, bool more}) _releases(Uint8List bytes) {
  final j = _object(bytes);
  final results = j['results'];
  if (results is! List) throw const FormatException('No results');
  final ids = <String>{};
  for (final r in results) {
    if (r case {'metadata': {'series': {'series_id': final int id}}} when id > 0) ids.add(id.toRadixString(36));
  }
  final total = (j['total_hits'] as num?)?.toInt() ?? 0, page = (j['page'] as num?)?.toInt() ?? 1;
  final per = (j['per_page'] as num?)?.toInt() ?? results.length;
  return (ids: ids.toList(), more: results.isNotEmpty && page * per < total);
}
