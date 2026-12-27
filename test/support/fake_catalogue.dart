// Answers in the shape MangaBaka's v1 API and MangaUpdates' releases search give them (fields as
// recorded from both on 2026-12-20), with made-up titles, people and addresses.
import 'dart:convert';
import 'dart:typed_data';

import 'package:hon/core/catalogue.dart';

class FakeTitle {
  const FakeTitle(this.id, this.title,
      {this.type = 'manhwa',
      this.genres = const ['fantasy'],
      this.tags = const ['Long Strip'],
      this.authors = const ['Han Jiwoo'],
      this.artists = const [],
      this.status = 'releasing',
      this.rating = 'safe',
      this.year = 2024,
      this.other = const {},
      this.mu = 0,
      this.state = 'active',
      this.english = '',
      this.fanEnglish = '',
      this.chapters = '40',
      this.coverWidth = 490});
  final int id;
  final String title, type, status, rating, state;
  final List<String> genres, tags, authors, artists;
  final int year;
  final String chapters;
  final int coverWidth;

  /// With [english], [title] is the romanized original and this the official English name;
  /// [fanEnglish] another English one that isn't marked so.
  final String english, fanEnglish;

  /// Language → name.
  final Map<String, String> other;

  /// MangaUpdates' numeric series id; 0 for none.
  final int mu;

  String get muId => mu == 0 ? '' : mu.toRadixString(36);
}

/// One series as MangaBaka's v1 search and series answers carry it. [base] is where covers are.
Map<String, Object?> mbSeries(FakeTitle t, {String base = 'https://cdn.example.test'}) => {
      'id': t.id,
      'state': t.state,
      'merged_with': t.state == 'merged' ? t.id + 1 : null,
      'canonical_url': 'https://catalogue.example.test/${t.type}/${t.id}',
      'title': t.title,
      'native_title': t.other['ko'],
      'romanized_title': t.other['ko-Latn'] ?? t.title,
      'secondary_titles': {
        'unknown': [for (final n in t.other.values) {'type': 'unknown', 'title': n, 'note': null}],
      },
      'cover': {
        'url_template': base.isEmpty ? null : '$base/cover/w{width}/${t.id}.{format}',
        'raw': {'url': '$base/raw/${t.id}', 'size': 1000, 'height': t.coverWidth * 10 ~/ 7, 'width': t.coverWidth, 'format': 'jpeg'},
        'x150': {'x1': '$base/x150/${t.id}'},
      },
      'authors': t.authors,
      'artists': t.artists,
      'description': 'A made-up story about ${t.title}.',
      'year': t.year,
      'published': {'start_date': '${t.year}-03-01', 'end_date': null},
      'status': t.status,
      'is_licensed': false,
      'has_anime': false,
      'anime': null,
      'content_rating': t.rating,
      'type': t.type,
      'original_language': 'ko',
      'rating': 70.5,
      'popularity': {
        'global': {'current': t.id, 'history': {'1d': t.id, '1w': t.id}},
      },
      'final_volume': null,
      'total_chapters': t.chapters,
      'links': const <String>[],
      'titles': [
        if (t.english.isEmpty)
          {'language': 'en', 'traits': <String>[], 'title': t.title, 'note': null, 'is_primary': true}
        else ...[
          {'language': 'ko-Latn', 'traits': ['native'], 'title': t.title, 'note': null, 'is_primary': true},
          if (t.fanEnglish.isNotEmpty) {'language': 'en', 'traits': <String>[], 'title': t.fanEnglish, 'note': null, 'is_primary': false},
          {'language': 'en', 'traits': ['official'], 'title': t.english, 'note': null, 'is_primary': true},
        ],
        for (final MapEntry(:key, :value) in t.other.entries)
          {'language': key, 'traits': ['native'], 'title': value, 'note': null, 'is_primary': false},
      ],
      'genres_v2': null,
      'genres': t.genres,
      'tags': t.tags,
      'last_updated_at': '2026-12-19T17:57:16.356Z',
      'relationships': null,
      'source': {
        'anilist': {'id': null, 'rating': null, 'rating_normalized': null},
        'manga_updates': {'id': t.mu == 0 ? null : t.muId, 'rating': null, 'rating_normalized': null},
      },
    };

/// A page of MangaBaka's search: [all] cut into pages of [size].
Map<String, Object?> mbSearch(List<FakeTitle> all, int page, int size, {String base = 'https://cdn.example.test'}) {
  final from = (page - 1) * size, to = (from + size).clamp(0, all.length);
  return {
    'status': 200,
    'pagination': {
      'count': all.length,
      'next': to < all.length ? 'https://api.example.test/v1/series/search?page=${page + 1}' : null,
      'previous': page > 1 ? 'https://api.example.test/v1/series/search?page=${page - 1}' : null,
      'page': page,
      'limit': size,
    },
    'data': [for (final t in all.sublist(from.clamp(0, all.length), to)) mbSeries(t, base: base)],
  };
}

/// MangaBaka's `/v1/source/manga-updates/{id}?with_series=true`.
Map<String, Object?> mbSource(FakeTitle? t, {String base = 'https://cdn.example.test'}) => {
      'status': 200,
      'data': {
        'source_response': null,
        'series': [if (t != null) mbSeries(t, base: base)],
      },
    };

/// MangaUpdates' `/v1/releases/search`, newest first: one release per entry of [series] (numeric
/// ids, repeated when a series had several).
Map<String, Object?> muReleases(List<int> series, int page, {int per = 100, int? total}) => {
      'total_hits': total ?? series.length,
      'page': page,
      'per_page': per,
      'results': [
        for (final (i, id) in series.indexed)
          {
            'record': {
              'id': 9000 + i,
              'title': 'Release $i',
              'chapter': '${i + 1}',
              'groups': [
                {'name': 'Made-up Group', 'group_id': 1},
              ],
              'release_date': '2026-12-20',
            },
            'metadata': {
              'series': {'series_id': id, 'title': 'Series $id', 'url': 'https://releases.example.test/series/$id'},
              'user_list': {'list_type': null},
            },
          },
      ],
    };

Uint8List jsonBytes(Object o) => Uint8List.fromList(utf8.encode(jsonEncode(o)));

/// Answers a [CatalogueFetch] from [route] (null: 404), counting what was asked.
class FakeFetch {
  FakeFetch(this.route);
  final Object? Function(Uri uri, Object? body) route;
  final asked = <String>[];

  Future<Uint8List> call(Uri uri, {Object? jsonBody}) async {
    asked.add(jsonBody == null ? '$uri' : '$uri ${jsonEncode(jsonBody)}');
    final answer = route(uri, jsonBody);
    if (answer == null) throw Exception('${uri.host}: HTTP 404');
    return jsonBytes(answer);
  }
}

/// A few made-up titles for screens that show the catalogue.
const sampleTitles = [
  FakeTitle(1, 'Moonlit Garden', genres: ['romance', 'drama'], other: {'ko': '달빛 정원'}),
  FakeTitle(2, 'Iron Harbor', genres: ['action'], type: 'manga'),
  FakeTitle(3, 'Paper Lanterns', genres: ['horror'], type: 'manhua'),
  FakeTitle(4, 'The Quiet Forge', genres: ['fantasy']),
  FakeTitle(5, 'Salt and Ember', genres: ['adventure'], status: 'completed'),
  FakeTitle(6, 'A Map of Small Rooms', genres: ['slice_of_life'], type: 'manga'),
];

/// MangaBaka answering [titles] from memory, decoded on this isolate (widget tests' fake clock
/// never lets another one answer).
MangaBaka memoryCatalogue({List<FakeTitle> titles = sampleTitles, List<FakeTitle> similar = const []}) => MangaBaka(
      FakeFetch((uri, body) {
        if (uri.path == '/v1/series/search') {
          final q = uri.queryParameters['q']?.toLowerCase();
          final types = uri.queryParametersAll['type'] ?? const [];
          final shown = [
            for (final t in titles)
              if ((q == null || t.title.toLowerCase().contains(q)) && (types.isEmpty || types.contains(t.type))) t,
          ];
          return mbSearch(shown, int.parse(uri.queryParameters['page'] ?? '1'), int.parse(uri.queryParameters['limit'] ?? '50'), base: '');
        }
        if (uri.path.endsWith('/similar')) return {'status': 200, 'data': [for (final t in similar) {'series': mbSeries(t, base: '')}]};
        if (uri.path.startsWith('/v1/source/manga-updates/')) return mbSource(null);
        if (uri.path == '/v1/releases/search') return muReleases(const [], 1);
        return null;
      }).call,
      api: Uri.parse('https://api.example.test'),
      releasesApi: Uri.parse('https://releases.example.test'),
      away: false,
    );
