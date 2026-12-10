import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

Gallery series(String source, String title, {String alt = '', List<double> numbers = const [], String lang = 'en', DateTime? last}) => Gallery(
      source: source,
      id: title.toLowerCase().replaceAll(' ', '-'),
      title: title,
      titleAlt: alt,
      kind: 'series',
      chapters: [
        for (final (i, n) in numbers.indexed)
          Chapter(id: 'c$n', title: '', number: n, language: lang, posted: i == numbers.length - 1 ? last : DateTime.utc(2025)),
      ],
    );

List<double> upTo(int n, {Set<int> skip = const {}}) => [for (var i = 1; i <= n; i++) if (!skip.contains(i)) i.toDouble()];

/// Search results without chapters; the series page has them.
class SeriesSource extends Source {
  final String _id, _name;
  final List<Gallery> full;
  SeriesSource(this._id, this._name, this.full);
  final details = <String>[];
  @override
  String get id => _id;
  @override
  String get name => _name;
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor}) async =>
      ResultPage([for (final g in full) Gallery(source: g.source, id: g.id, title: g.title, titleAlt: g.titleAlt, kind: g.kind)]);
  @override
  Future<Gallery> detail(Gallery g) async {
    details.add(g.id);
    return full.firstWhere((f) => f.id == g.id);
  }

  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('titles match across punctuation, accents, brackets and alternative titles', () {
    expect(titleKey('Solo Leveling (Official)'), titleKey('solo-leveling'));
    expect(titleKey('Pokémon: Adventures'), titleKey('pokemon adventures'));
    expect(titleKey('[Group] '), 'group', reason: 'all brackets: kept');
    final groups = groupVersions({
      'a': [series('a', 'Solo Leveling'), series('a', 'Other')],
      'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')],
      'c': [series('c', 'Unrelated')],
    });
    expect(groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);
  });

  test('series and single galleries with the same name are not the same title', () {
    final g = Gallery(source: 'b', id: 'x', title: 'Solo Leveling', pages: 20);
    expect(groupVersions({'a': [series('a', 'Solo Leveling')], 'b': [g]}), isEmpty);
  });

  test('titles near the top of the results come first; a source counts once per title', () {
    final groups = groupVersions({
      'a': [series('a', 'First'), series('a', 'Second'), series('a', 'Second', alt: 'dup')],
      'b': [series('b', 'Second'), series('b', 'First')],
    });
    expect(groups.map((g) => g.copies.first.title), ['First', 'Second']);
    expect(groups[1].copies.length, 2);
  });

  test('stats count only chapters the user reads, one per number', () {
    final g = series('a', 'T', numbers: [...upTo(10, skip: {4, 5}), 10]);
    final s = versionStats(g, const ChapterFilter());
    expect((s.chapters, s.last, s.missing), (8, 10.0, 2));
    final es = versionStats(series('a', 'T', numbers: upTo(5), lang: 'es'), const ChapterFilter(languages: {'en'}));
    expect(es.chapters, 0, reason: 'a copy in another language holds nothing for this reader');
  });

  test('ranking: most chapters, then the preferred source, fewer gaps, newer; avoided last', () {
    (Gallery, VersionStats) v(String src, int n, {int missing = 0, DateTime? updated}) =>
        (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, last: n.toDouble(), missing: missing, updated: updated));
    final copies = [v('a', 100), v('b', 120, missing: 3), v('c', 120), v('d', 150), v('e', 90, updated: DateTime.utc(2026, 12))];
    String order(VersionRanking r) => rankVersions(copies, r).map((c) => c.$1.source).join();
    expect(order(const VersionRanking()), 'dcbae');
    expect(order(const VersionRanking(avoid: {'d'})), 'cbaed');
    expect(order(const VersionRanking(prefer: {'b'})), 'dbcae', reason: 'preferred wins only among copies as complete');
    expect(order(const VersionRanking(by: 'fresh')), 'edcba');
    expect(rankVersions(copies, const VersionRanking(prefer: {'delta'}), nameOf: (id) => id == 'd' ? 'Delta' : id).first.$1.source, 'd');
  });

  testWidgets('an all-sources search names the most complete copy of a title several sources have', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final b = app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling (Official)', numbers: upTo(120, skip: {7}))]);
    app.sources['c'] = SeriesSource('c', 'Gamma', [series('c', 'Something else', numbers: upTo(3))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(a.details, ['solo-leveling']);
    expect(b.details, ['solo-leveling-(official)']);
    expect(find.text('Best versions'), findsOneWidget);
    expect(find.textContaining('Beta · 119 chapters · up to 120 · 1 missing', findRichText: true), findsOneWidget);
    expect(find.textContaining('Alpha · 80 chapters', findRichText: true), findsNothing, reason: 'the others fold away');
    await t.tap(find.text('+1'));
    await t.pumpAndSettle();
    expect(find.textContaining('Alpha · 80 chapters · no gaps', findRichText: true), findsOneWidget);
    expect(find.textContaining('Gamma ·', findRichText: true), findsNothing, reason: 'one source only: nothing to compare');

    app.settings.set('versions.show', false);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
