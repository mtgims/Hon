import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:hon/ui/browse.dart' show AllSourcesResults;
import 'package:hon/ui/gallery_card.dart' show GalleryCard;
import 'package:image/image.dart' as img;
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/copies.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/page_check.dart';
import 'package:hon/core/versions.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/widgets.dart' show timeAgo;
import 'package:material_ui/material_ui.dart';

import 'browse_test.dart' show HeldSource;
import 'support/copies.dart';
import 'favorites_test.dart' show start;
import 'package:hon/core/work.dart';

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
/// Answers series pages once [gate] opens.
class SlowSource extends SeriesSource {
  final gate = Completer<void>();
  SlowSource(super.id, super.name, super.full);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return super.detail(g);
  }
}

/// Its search answers once [gate] opens.
class SlowSearch extends SlowSource {
  SlowSearch(String id) : super(id, id, const []);
  bool asked = false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    asked = true;
    await gate.future;
    return ResultPage([]);
  }
}

class AskedSource extends SlowSource {
  AskedSource(super.id, super.name, super.full);
  bool asked = false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) {
    asked = true;
    return super.detail(g, stop: stop);
  }
}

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
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async =>
      ResultPage([for (final g in full) Gallery(source: g.source, id: g.id, title: g.title, titleAlt: g.titleAlt, kind: g.kind)]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    details.add(g.id);
    return full.firstWhere((f) => f.id == g.id);
  }

  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Answers like the real sites give: search results with only a main title, series
/// pages with an alternative one. A search finds a title by either, as the sites do.
class SiteLike extends Source {
  final String _id, _name;
  final List<Gallery> pages;

  /// Lists everything for any search, as a site's loose matching may.
  final bool loose;
  final List<String> langs;
  SiteLike(this._id, this._name, this.pages, {this.loose = false, this.langs = const []});
  final searched = <String>[];
  @override
  List<String> get languages => langs;
  @override
  String get id => _id;
  @override
  String get name => _name;
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searched.add(q.text);
    final k = titleKey(q.text);
    return ResultPage([
      for (final g in pages)
        if (loose || titleKeys(g).any((t) => t.contains(k))) Gallery(source: g.source, id: g.id, title: g.title, kind: 'series'),
    ]);
  }

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => pages.firstWhere((p) => p.id == g.id);
  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Pages at `[base]/<page index>`; every page is the same picture.
class PageSource extends SeriesSource {
  final String base;
  PageSource(String id, this.base) : super(id, id, []);
  final asked = <String>[];

  /// Where the pages of some chapters are, by id.
  Map<String, String> wider = const {};
  @override
  Future<Gallery> chapter(Gallery series, String chapterId) async => series.chapterOf(series.chapters.firstWhere((c) => c.id == chapterId))..pages = 20;
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async {
    asked.add('${g.chapter}#$index');
    return Uri.parse('${wider[g.chapter] ?? base}/$index');
  }
}

/// Series pages wait for [gate].
/// [results] as each source's copies with their facts, as a search session hands them to grouping:
/// worked out once per copy.
List<List<(Gallery, CopyFacts)>> bySource(Map<String, List<Gallery>> results) => [
      for (final l in results.values) [for (final g in l) (g, _facts[g] ??= CopyFacts(g))],
    ];
final _facts = Expando<CopyFacts>();

class GatedSeries extends Source {
  GatedSeries(this.id, this.gate);
  @override
  final String id;
  final Completer<void> gate;
  @override
  String get name => id;
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async =>
      ResultPage([Gallery(source: id, id: '1', title: q.text, kind: 'series')]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate.future;
    return Gallery(source: id, id: g.id, title: g.title, kind: 'series', chapters: [
      for (var i = 1; i <= 3; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('titles match across punctuation, accents, brackets and alternative titles', () {
    expect(titleKey('Solo Leveling (Official)'), titleKey('solo-leveling'));
    expect(titleKey('Pokémon: Adventures'), titleKey('pokemon adventures'));
    expect(titleKey('[Group] '), 'group', reason: 'all brackets: kept');
    expect(titleKey("The Extra’sAcademy Survival Guide"), titleKey("The Extra's Academy Survival Guide"), reason: 'MangaOnline.fun and Atsumaru, 2026-12-18');
    expect(titleKey('Na Honjaman LevelUp'), titleKey('Na Honjaman Level Up'));
    final groups = groupVersions({
      'a': [series('a', 'Solo Leveling'), series('a', 'Other')],
      'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')],
      'c': [series('c', 'Unrelated')],
    });
    expect(groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);
  });

  test('a search\'s groups are worked out on another isolate, on the latest answers only', () async {
    var told = 0;
    final waits = <Completer<void>>[];
    final grouping = VersionGrouping(changed: () {
      told++;
      for (final w in waits) {
        if (!w.isCompleted) w.complete();
      }
    });
    Future<void> next() {
      final w = Completer<void>();
      waits.add(w);
      return w.future.timeout(const Duration(seconds: 10));
    }

    final a = [series('a', 'Solo Leveling'), series('a', 'Other')];
    final results = {'a': a, 'b': [series('b', 'Na Honjaman Level Up', alt: 'Only I Level Up; Solo Leveling')]};
    final first = next();
    grouping.update(bySource(results), const {});
    expect(grouping.groups, isEmpty, reason: 'nothing grouped on the calling thread');
    await first;
    expect(grouping.groups.map((g) => g.copies.map((c) => c.source)), [
      ['a', 'b']
    ]);

    final last = next();
    for (var i = 0; i < 10; i++) {
      grouping.update(bySource({...results, 'c$i': [series('c$i', 'Other')]}), const {});
    }
    await last;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(told, lessThanOrEqualTo(3), reason: 'answers that came while it grouped are grouped together');
    expect(grouping.groups.map((g) => g.copies.map((c) => c.source).toSet()), containsAll([
      {'a', 'b'},
      {'a', 'c9'},
    ]));

    grouping.dispose();
    grouping.update(bySource({'x': [series('x', 'Solo Leveling')], 'y': [series('y', 'Solo Leveling')]}), const {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(grouping.groups.first.copies.first.source, isNot('x'), reason: 'disposed: nothing more is grouped');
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
    String order(VersionRanking r) => r.rank(copies).map((c) => c.$1.source).join();
    expect(order(const VersionRanking()), 'dcbae');
    expect(order(const VersionRanking(avoid: {'d'})), 'cbaed');
    expect(order(const VersionRanking(prefer: {'b'})), 'dbcae', reason: 'preferred wins only among copies as complete');
    expect(order(const VersionRanking(by: 'fresh')), 'edcba');
    expect(VersionRanking(prefer: const {'delta'}, nameOf: (id) => id == 'd' ? 'Delta' : id).rank(copies).first.$1.source, 'd');
  });


  test('page quality: sharper wins among equally complete copies, sharpest first when asked; broken pages go last', () {
    (Gallery, VersionStats) v(String src, int n, int px, {bool broken = false, bool slow = false}) =>
        (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, last: n.toDouble(), px: px, broken: broken, slow: slow));
    final copies = [v('a', 100, 800), v('b', 100, 1600), v('c', 100, 1500), v('d', 90, 2000), v('e', 200, 0, broken: true)];
    String order(VersionRanking r) => r.rank(copies).map((c) => c.$1.source).join();
    expect(order(const VersionRanking()), 'bcade', reason: '1500 and 1600 are within 15%: search order breaks the tie');
    expect(order(const VersionRanking(by: 'quality')), 'dbcae');
    expect(const VersionRanking().rank([v('a', 10, 1000, slow: true), v('b', 10, 1000)]).first.$1.source, 'b');
  });

  test('copies kept apart never group again', () {
    final a = series('a', 'Solo Leveling'), b = series('b', 'Solo Leveling'), c = series('c', 'Solo Leveling');
    expect(groupVersions({'a': [a], 'b': [b], 'c': [c]}).single.copies.length, 3);
    final apart = {apartKey(c, a), apartKey(c, b)};
    expect(groupVersions({'a': [a], 'b': [b], 'c': [c]}, apart: apart).single.copies.map((g) => g.source), ['a', 'b']);
    expect(apartKey(a, b), apartKey(b, a));
  });

  test('a stray chapter number counts for nothing: not as a chapter, the last one, gaps or the sample', () {
    // As a site lists them: 640 chapters, one of them numbered 6235.
    final wrong = series('a', 'T', numbers: [...upTo(639), 6235]), right = series('b', 'T', numbers: upTo(640));
    final s = versionStats(wrong, const ChapterFilter());
    expect((s.chapters, s.last, s.missing), (639, 639.0, 0));
    expect([for (final c in sampleChapters(wrong, const ChapterFilter())) c.id], ['c320.0', 'c160.0', 'c480.0']);
    expect(const VersionRanking().rank([(wrong, s), (right, versionStats(right, const ChapterFilter()))]).first.$1.source, 'b');
    expect(strayFrom([...upTo(147), 301]), 301);
    expect(strayFrom([...upTo(640), 5000, 20000]), 5000);
    expect(strayFrom([...upTo(20), 101]), null, reason: 'a new season');
    expect(strayFrom([...upTo(7), for (var i = 244; i < 282; i++) i.toDouble()]), null, reason: 'most of what it has');
    expect(strayFrom([...upTo(300), 340]), null, reason: 'a gap');
  });

  test('copies only their pages tell apart', () {
    (Gallery, VersionStats) v(String src, int n, int px, {int missing = 0, bool broken = false}) =>
        (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, last: n.toDouble(), px: px, missing: missing, broken: broken));
    String tied(VersionRanking r, List<(Gallery, VersionStats)> l) => r.tied(r.rank(l)).map((g) => g.source).join();
    final copies = [v('a', 100, 800), v('b', 100, 1600), v('c', 100, 700, missing: 2), v('d', 90, 2000), v('e', 100, 0, broken: true)];
    expect(tied(const VersionRanking(), copies), 'ba');
    expect(tied(const VersionRanking(prefer: {'a'}), copies), '', reason: 'the preferred one is best whatever its pages');
    expect(tied(const VersionRanking(by: 'quality'), copies), 'dbac', reason: 'pages come first');
    expect(tied(const VersionRanking(), [copies.first]), '');
  });

  test('the sample pages: from chapters across the title in your languages, a page from the middle', () {
    final g = series('a', 'T', numbers: [1, 2, 3]);
    g.chapters.add(const Chapter(id: 'es9', title: '', number: 9, language: 'es'));
    expect([for (final c in sampleChapters(g, const ChapterFilter(languages: {'en'}))) c.id], ['c2.0', 'c1.0', 'c3.0']);
    expect(sampleChapters(series('a', 'T', numbers: []), const ChapterFilter()), isEmpty);
    expect(samplePages(20), [10, 5, 15]);
    expect(samplePages(2), [1, 0]);
    expect(samplePages(0), [1, 0]);
    expect(samplePages(1), [0]);
  });


  group('grouping, from what the live sites answered (2026-12-10)', () {
    Gallery g(String src, String title, {String alt = '', List<String> by = const [], String id = ''}) => Gallery(
        source: src, id: id.isEmpty ? title : id, title: title, titleAlt: alt, kind: 'series', tags: [for (final b in by) Tag.parse('author:$b')]);
    List<List<String>> groups(Map<String, List<Gallery>> r) => [for (final gr in groupVersions(r)) [for (final c in gr.copies) '${c.source}:${c.title}']];

    test('a series one source lists twice, once under each name, is one title', () {
      const by = ['Kwon Sun-gyu'];
      Gallery n(Gallery g, int chapters) => g..chapters.addAll([for (final x in upTo(chapters)) Chapter(id: '$x', title: '', number: x)]);
      Map<String, List<Gallery>> sites({int second = 313, List<String> its = by}) => {
            'mo': [
              n(g('mo', 'Latna Saga: Survival of a Sword King', by: by), 313),
              n(g('mo', 'Survival Story of a Sword King in a Fantasy World', alt: 'Latna Saga: Survival of a Sword King', by: its), second),
            ],
            'wc': [g('wc', 'Latna Saga: Survival of a Sword King', by: by)],
            'as': [g('as', 'Survival Story of a Sword King in a Fantasy World', by: by)],
          };
      expect(groups(sites()), [
        ['mo:Latna Saga: Survival of a Sword King', 'mo:Survival Story of a Sword King in a Fantasy World', 'wc:Latna Saga: Survival of a Sword King',
          'as:Survival Story of a Sword King in a Fantasy World'],
      ]);
      expect(groups(sites(second: 40)).length, 2, reason: 'a sequel or a side story: another number of chapters');
      expect(groups(sites(its: ['Someone else'])).single, hasLength(2), reason: 'another author: the second is another title');
    });

    test('pen names on one site and real names on another are one title when the names and chapters are the same', () {
      Map<String, List<Gallery>> sites({String alt = 'Igye Geomwang Saengjongi / 이계 검왕 생존기 / Survival Story of a Sword King', int last = 313}) => {
            'at': [g('at', 'Latna Saga: Survival of a Sword King', alt: alt, by: ['Im Gyeongbae', 'Gwon Sungyu'])..chapters.addAll([for (final x in upTo(last)) Chapter(id: '$x', title: '', number: x)])],
            'md': [g('md', 'Latna Saga: Survival of a Sword King', alt: alt, by: ['SoonQ', 'Khit'])..chapters.addAll([for (final x in upTo(313)) Chapter(id: '$x', title: '', number: x)])],
          };
      expect(groups(sites()).single, hasLength(2));
      expect(groups(sites(alt: '')), isEmpty, reason: 'one name in common, as two works called Monster');
      expect(groups(sites(last: 90)), isEmpty, reason: 'a remake by others');
    });

    test('the names a title listed twice gives both times still count', () {
      const alt = '이계 검왕 생존기 / Igye Geomwang Saengjongi / Otherworldly Sword King';
      Gallery n(Gallery g) => g..chapters.addAll([for (final x in upTo(313)) Chapter(id: '$x', title: '', number: x)]);
      expect(
          groups({
            'mo': [
              n(g('mo', 'Latna Saga', alt: '$alt / Sword King', by: ['SoonQ'])),
              n(g('mo', 'Sword King', alt: '$alt / Latna Saga', by: ['SoonQ'])),
            ],
            'at': [n(g('at', 'Survival Record', alt: alt, by: ['Gwon Sungyu']))],
          }).single,
          hasLength(3));
    });

    test('a source listing another edition under the same name splits no title (Tower of God and its Book Version)', () {
      expect(
          groups({
            'md': [
              g('md', 'Sin-ui Tap', alt: 'Tower of God / 신의 탑', by: ['SIU']),
              g('md', 'Tower of God (Book Version)', alt: 'Tower of God / 신의 탑', by: ['SIU']),
            ],
            'kt': [g('kt', 'Tower of God', alt: 'Torre de Dios / Kami no Tou', by: ['SIU'])],
            'mo': [g('mo', 'Tower of God', alt: 'Turm Gottes', by: ['SIU'])],
            'lc': [g('lc', 'Torre de Dios')],
          }).map((l) => l.toSet()),
          [
            {'md:Sin-ui Tap', 'kt:Tower of God', 'mo:Tower of God', 'lc:Torre de Dios'},
          ]);
    });

    test('a name two of a source\'s titles share still links the titles it heads elsewhere', () {
      expect(
          groups({
            'md': [g('md', 'Fate: Zero', alt: 'Fate'), g('md', 'Fate: Apocrypha', alt: 'Fate')],
            'a': [g('a', 'Fate')],
            'b': [g('b', 'Fate')],
          }),
          [
            ['a:Fate', 'b:Fate']
          ]);
    });

    test('a name with its language in brackets is that name', () {
      expect(
          groups({
            'a': [g('a', 'Kami no Tou', alt: '신의 탑 (Korean) / Gudstårn (Danish)')],
            'b': [g('b', 'Tower of God', alt: '신의 탑')],
          }).single,
          hasLength(2));
    });

    test('short works by others that share their translated names, and an author\'s short sequel, stay apart', () {
      Gallery n(Gallery g, int last) => g..chapters.addAll([for (final x in upTo(last)) Chapter(id: '$x', title: '', number: x)]);
      Map<String, List<Gallery>> monsters(int last) => {
            for (final (src, by) in [('a', 'Kim Hana'), ('b', 'Sato Ken')]) src: [n(g(src, 'Monster', alt: '몬스터 / モンスター', by: [by]), last)],
          };
      expect(groups(monsters(5)), isEmpty, reason: 'many short works end on chapter 5');
      expect(groups(monsters(162)).single, hasLength(2), reason: 'a pen name on one of them');
      Map<String, List<Gallery>> sequel({String first = ''}) => {
            'a': [n(g('a', 'Rain', alt: first, by: ['Kim Hana']), 1), n(g('a', 'Rain: After', alt: 'Rain', by: ['Kim Hana']), 1)],
            'b': [n(g('b', 'Rain', by: ['Kim Hana']), 1)],
          };
      expect(groups(sequel()).single, ['a:Rain', 'b:Rain']);
      expect(groups(sequel(first: 'Rain: After')).single, hasLength(3), reason: 'each gives the other\'s name: one listed twice');
    });

    test('a franchise name two arcs share links neither (Re:Zero)', () {
      expect(
          groups({
            'at': [
              g('at', 'Re:ZERO -Starting Life in Another World-, Chapter 3: Truth of Zero', alt: 'Re: Life in a different world from zero'),
              g('at', 'Re:ZERO -Starting Life in Another World-, Chapter 1: A Day in the Capital', alt: 'Re: Life in a different world from zero'),
            ],
            'mb': [g('mb', 'Re:Zero kara Hajimeru Isekai Seikatsu: Dai 1-shou—Outo no Ichinichi-hen', alt: 'Re: Life in a different world from zero')],
            'wc': [g('wc', 'Re:ZERO -Starting Life in Another World- Chapter 3 - Truth of Zero', alt: 'Re:Zero kara Hajimeru Isekai Seikatsu - Daisanshou - Truth of Zero')],
          }),
          [
            ['at:Re:ZERO -Starting Life in Another World-, Chapter 3: Truth of Zero', 'wc:Re:ZERO -Starting Life in Another World- Chapter 3 - Truth of Zero']
          ]);
    });

    test('a name that heads one title and is another\'s alternative stays with the first (One Piece and its colored edition)', () {
      expect(
          groups({
            'at': [g('at', 'ONE PIECE', alt: 'Wanpiisu'), g('at', 'One Piece (Color)', alt: 'ONE PIECE')],
            'wc': [g('wc', 'One Piece'), g('wc', 'One Piece (Color)', alt: 'One Piece - Digital Colored Comics')],
            'mt': [g('mt', '[English] One Piece - Digital Colored Comics')],
            'md': [g('md', 'One Piece', alt: 'ワンピース'), g('md', 'One Piece', alt: 'わんぴいす', id: 'dup')],
          }),
          [
            ['at:ONE PIECE', 'wc:One Piece', 'md:One Piece'],
            ['at:One Piece (Color)', 'wc:One Piece (Color)', 'mt:[English] One Piece - Digital Colored Comics'],
          ]);
    });

    test('doujinshi, novels and colored editions stay apart from the series', () {
      expect(
          groups({
            'mt': [g('mt', 'Boku no Hero Academia - &- (Doujinshi)')],
            'sm': [g('sm', 'Boku no Hero Academia'), g('sm', 'Tensei Shitara Slime Datta Ken (Novela)', alt: 'Tensei Shitara Slime Datta Ken')],
            'zt': [g('zt', 'Tensei Shitara Slime Datta Ken [Web Novel]')],
            'lc': [g('lc', 'My Hero Academia (Official Colored)', alt: 'Boku no Hero Academia'), g('lc', 'Aquella vez que me convertí en Slime', alt: 'Tensei Shitara Slime Datta Ken')],
            'mb': [g('mb', 'My Hero Academia (Full Colored)', alt: 'Boku no Hiiroo Akademia'), g('mb', 'Tensei Shitara Slime Datta Ken')],
            'sh': [g('sh', 'El Comienzo Después Del Fin *NOVELA', alt: 'The Beginning After The End')],
            'at': [g('at', 'The Beginning After the End')],
          }),
          [
            ['lc:Aquella vez que me convertí en Slime', 'mb:Tensei Shitara Slime Datta Ken'],
          ]);
    });

    test('the same name by other authors is another work (Monster); romanization and name order still match', () {
      expect(
          groups({
            'sm': [g('sm', 'Monster', by: ['naoki urasawa'])],
            'mb': [g('mb', 'Monster', by: ['urasawa naoki'])],
            'wt': [g('wt', 'Monster', by: ['lee eun-jae'])],
            'md': [g('md', 'Monster', by: ['lee eun-jae (이은재)'])],
            'hm': [g('hm', 'Berserk', by: ['desconocido'])],
            'lc': [g('lc', 'Berserk', by: ['miura kentarou', 'mori kouji'])],
            'sh': [g('sh', 'Berserk', by: ['miura kentaro'])],
          }).map((l) => l.toSet()),
          unorderedEquals([
            {'sm:Monster', 'mb:Monster'},
            {'wt:Monster', 'md:Monster'},
            {'hm:Berserk', 'lc:Berserk', 'sh:Berserk'},
          ]));
    });
  });

  test('sites crediting authors differently, and copies crediting none, still make one group (Nano Machine, Ragnarok)', () {
    Gallery g(String src, String title, [List<String> by = const []]) =>
        Gallery(source: src, id: title, title: title, kind: 'series', tags: [for (final b in by) Tag.parse('author:$b')]);
    final groups = groupVersions({
      'hm': [g('hm', 'Nano Machine', ['desconocido'])],
      'at': [g('at', 'Nano Machine', ['hanjungwollya', 'geobalhan', 'geumgangbulgoe'])],
      'zt': [g('zt', 'Nano Machine')],
      'sh': [g('sh', 'Nano Machine', ['hanjung wolya (historia) geumgang bulgoe (arte)'])],
      'md': [g('md', 'Nano Machine', ['great h (현절무)', 'hanjung wolya (한중월야)', 'ggbg (금강불괴)'])],
      'mb': [g('mb', 'Nano Machine', ['great h', 'hanjung wolya', 'ggbg'])],
      'wc': [g('wc', 'Solo Leveling: Ragnarok', ['dangdo', 'jin', 'redice studio'])],
      'ab': [g('ab', 'Solo Leveling: Ragnarok', ['daul', 'do dang', 'redice'])],
      'tm': [g('tm', 'Solo Leveling Ragnarok', ['daul', 'redice studio'])],
      'ol': [g('ol', 'Solo Leveling: Ragnarok')],
    });
    expect([for (final gr in groups) gr.copies.length], [6, 4]);
  });

  test('chapters count by whole number; My languages pick what counts when no chapter language is set', () {
    final parts = series('a', 'T', numbers: [1, 1.1, 1.2, 2, 2.1, 3]);
    expect(versionStats(parts, const ChapterFilter()).chapters, 3);
    final mixed = series('a', 'T', numbers: upTo(10), lang: 'en')..chapters.addAll([for (var i = 1; i <= 4; i++) Chapter(id: 'es$i', title: '', number: i.toDouble(), language: 'es-419')]);
    expect(versionStats(mixed, const ChapterFilter(onePerNumber: false), languages: {'es'}).chapters, 4);
    expect(versionStats(mixed, const ChapterFilter(languages: {'en'}, onePerNumber: false), languages: {'es'}).chapters, 10, reason: 'Chapter languages win');
  });

  test('copies in the user\'s languages rank first, the others stay', () {
    (Gallery, VersionStats) v(String src, int n, String lang) => (Gallery(source: src, id: src, title: 'T', kind: 'series'), VersionStats(chapters: n, language: lang));
    final copies = [v('en', 300, 'en'), v('es', 200, 'es-419'), v('unknown', 250, '')];
    expect(const VersionRanking(languages: {'es'}).rank(copies).map((c) => c.$1.source), ['es', 'unknown', 'en']);
    expect(VersionRanking(languages: const {'es'}, languagesOf: (_) => ['es']).rank(copies).map((c) => c.$1.source), ['unknown', 'es', 'en']);
    expect(const VersionRanking().rank(copies).first.$1.source, 'en');
  });

  test('a title\'s copies make a row per language: yours first, then what was searched, then the most copies', () {
    Gallery c(String src, String title) => Gallery(source: src, id: src, title: title, kind: 'series');
    final langs = {'en1': {'en'}, 'en2': {'en'}, 'es1': {'es'}, 'es2': {'es'}, 'es3': {'es'}, 'es4': {'es'}, 'fr': {'fr'}, 'multi': {'en', 'ru'}};
    final gr = VersionGroup([c('es1', 'Guía'), c('es2', 'Guía'), c('es3', 'Guía'), c('es4', 'Guía'), c('en1', 'The Guide'), c('en2', 'The Guide'), c('fr', 'Le Guide'), c('multi', 'The Guide'), c('unknown', 'The Guide')]);
    List<String> rows({List<String> mine = const [], String query = ''}) =>
        [for (final r in languageRows(gr, (g) => langs[g.source], mine: mine, query: query)) '${r.language}: ${[for (final g in r.group.copies) g.source].join(' ')}'];
    expect(rows(query: 'The Guide'), ['en: en1 en2 multi unknown', 'es: es1 es2 es3 es4'], reason: 'one copy in French or Russian is nothing to choose from');
    expect(rows(), ['es: es1 es2 es3 es4 unknown', 'en: en1 en2 multi'], reason: 'most copies first');
    expect(rows(mine: ['fr', 'en'], query: 'Guía').map((r) => r.split(':').first), ['en', 'es'], reason: 'French has one copy; English is yours');
    expect(languageRows(VersionGroup([c('a', 'T'), c('b', 'T')]), (_) => null).single.language, '', reason: 'no copy says');
  });

  test("a copy's chapter languages are kept while its chapter list stays the same, and read again for a new one", () async {
    final dir = await Directory.systemTemp.createTemp('hon-langs');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final g = Gallery(source: 'a', id: '1', title: 'Solo Leveling', kind: 'series', chapters: [
      const Chapter(id: '1', title: '', number: 1, language: 'es-419'),
      const Chapter(id: '2', title: '', number: 2, language: 'EN'),
    ]);
    loader.fetched[g.key] = g;
    expect(loader.languagesOf(g), {'es', 'en'});
    expect(identical(loader.languagesOf(g), loader.languagesOf(g)), isTrue);
    // A series page that comes in parts gets a longer list once the rest is in.
    g.chapters = [...g.chapters, const Chapter(id: '3', title: '', number: 3, language: 'ru')];
    expect(loader.languagesOf(g), {'es', 'en', 'ru'});
  });

  test('titles go by how close a name is to what was searched, then in the order they came', () {
    VersionGroup t(String title, [String alt = '']) => VersionGroup([
          Gallery(source: 'a', id: title, title: title, kind: 'series', titleAlt: alt),
          Gallery(source: 'b', id: title, title: title, kind: 'series'),
        ]);
    List<String> order(String query, List<VersionGroup> groups) => [for (final gr in NameMatch(query).order(groups)) gr.copies.first.title];
    final saga = [t('Vinland Saga'), t('New Saga'), t('Latna Saga: Survival of a Sword King'), t('Romsen Saga')];
    expect(order('latna saga', saga), ['Latna Saga: Survival of a Sword King', 'Vinland Saga', 'New Saga', 'Romsen Saga']);
    expect(order('latina saga', saga).first, 'Latna Saga: Survival of a Sword King', reason: 'a letter off');
    expect(order('sword king', saga).first, 'Latna Saga: Survival of a Sword King');
    expect(order('saga', saga), ['Vinland Saga', 'New Saga', 'Latna Saga: Survival of a Sword King', 'Romsen Saga'], reason: 'all have it');
    expect(order('', saga).first, 'Vinland Saga');
    final tower = [t('Tower of God: Urek Mazino', 'Tower of God'), t('The Tower'), t('Tower of God', 'Sin-ui Tap')];
    expect(order('tower of god', tower), ['Tower of God', 'Tower of God: Urek Mazino', 'The Tower'], reason: 'its own title before another name');
    final spider = [t('Spider-Man: So What'), t('Kumo Desu ga, Nani ka?', "So I'm a Spider, So What?")];
    expect(order("so i'm a spider so what", spider).first, 'Kumo Desu ga, Nani ka?');
    expect(order('ran', [t('Man'), t('Ran')]), ['Ran', 'Man']);
    expect(order('naruto', [t('Boruto'), t('Naruto Gaiden')]), ['Naruto Gaiden', 'Boruto']);
    expect(order('one piec', [t('One Piece Party'), t('One Piece')]).first, 'One Piece');

    String? meant(String query, List<VersionGroup> groups) => NameMatch(query).meant(groups)?.copies.first.title;
    expect(meant('latina saga', saga), 'Latna Saga: Survival of a Sword King');
    expect(meant('sword king', saga), 'Latna Saga: Survival of a Sword King');
    expect(meant('saga', saga), isNull, reason: 'four titles have it');
    expect(meant('berserk', saga), isNull);
    expect(meant('extras acad', [t("The Extra's Academy"), t("The Extra's Academy (Novel)")]), isNull, reason: 'a word cut short in the middle of a name');
    expect(meant("the extra's acad", [t("The Extra's Academy (Novel)"), t("The Extra's Academy")]), "The Extra's Academy");
  });

  test('the same edition words in another order are the same edition', () {
    Gallery c(String src, String title) => Gallery(source: src, id: src, title: title, kind: 'series');
    expect(CopyFacts(c('a', 'Solo Leveling Novel Colored')).kind, CopyFacts(c('b', 'Solo Leveling Colored Novel')).kind);
  });

  test('the grouping isolate keeps the copies it was sent: answers that reuse, drop and add copies group as on the spot', () async {
    final waits = <Completer<void>>[];
    final grouping = VersionGrouping(changed: () {
      for (final w in waits) {
        if (!w.isCompleted) w.complete();
      }
    });
    addTearDown(grouping.dispose);
    Future<void> settle(Map<String, List<Gallery>> results) async {
      final w = Completer<void>();
      waits.add(w);
      grouping.update(bySource(results), const {});
      await w.future.timeout(const Duration(seconds: 10));
    }

    final solo = series('a', 'Solo Leveling'), other = series('a', 'Other'), only = series('b', 'Na Honjaman Level Up', alt: 'Solo Leveling');
    final steps = [
      {'a': [solo, other]},
      {'a': [solo, other], 'b': [only]},
      {'b': [only], 'c': [series('c', 'Other'), series('c', 'Solo Leveling')]},
      {'a': [other], 'b': [only, series('b', 'Other')], 'd': [series('d', 'Solo Leveling')]},
    ];
    for (final r in steps) {
      await settle(r);
      List<Set<String>> keys(List<VersionGroup> gs) => [for (final g in gs) {for (final c in g.copies) c.key}];
      expect(keys(grouping.groups), keys(groupVersions(r)));
    }
    expect([for (final g in grouping.groups) g.copies.map((c) => c.source).toSet()], unorderedEquals([
      {'a', 'b'},
      {'b', 'd'},
    ]));
  });

  test('other sources are searched for copies a few at a time', () async {
    final dir = await Directory.systemTemp.createTemp('hon-others');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    final held = <Completer<void>>[];
    HeldSource.running = 0;
    HeldSource.most = 0;
    app.sources.clear();
    for (var i = 0; i < 9; i++) {
      app.sources['s$i'] = HeldSource('s$i', held);
    }
    app.copies.atOnce = 2;
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final search = NameSearch.title(app.copies, loader, Gallery(source: 'mine', id: 'x', title: 'Some title'), changed: () {})..askAll(app.sources.values);
    await pumpEventQueue();
    expect(held.length, 2);
    while (held.any((c) => !c.isCompleted)) {
      for (final c in [...held.where((c) => !c.isCompleted)]) {
        c.complete();
      }
      await pumpEventQueue();
    }
    await search.done;
    expect(search.results.length, 9, reason: 'each source searched');
    expect(HeldSource.most, 2);
  });

  test('a copy is worth moving to for new chapters, filled gaps or larger pages, not for a chapter 0 or a day ahead', () {
    final g = series('a', 'T'), o = series('b', 'T');
    bool worth(VersionStats there, VersionStats mine, {VersionRanking by = const VersionRanking()}) => by.worthIt((o, there), (g, mine), now: DateTime.utc(2026, 12, 24));
    final now = DateTime.utc(2026, 12, 24);
    VersionStats s(int chapters, double last, {int missing = 0, int days = 1, int px = 800, bool broken = false}) =>
        VersionStats(chapters: chapters, last: last, missing: missing, updated: now.subtract(Duration(days: days)), px: px, broken: broken);
    expect(worth(s(200, 199, days: 2), s(199, 199)), isFalse, reason: 'a chapter 0');
    expect(worth(s(373, 373), s(372, 372, days: 2)), isFalse, reason: 'a day ahead');
    expect(worth(s(234, 607, missing: 373), s(232, 232)), isFalse, reason: 'a stray number');
    expect(worth(s(119, 119, px: 900), s(119, 119, px: 800)), isFalse);
    expect(worth(s(110, 110), s(119, 119, px: 300)), isFalse, reason: 'fewer chapters');
    expect(worth(s(110, 111, missing: 1, days: 90), s(103, 103)), isFalse, reason: 'its site stopped months ago');
    expect(worth(s(273, 273, days: 90, px: 1623), s(271, 271, days: 42, px: 1200)), isTrue, reason: 'finished long ago in both');
    expect(worth(s(135, 135), s(132, 132)), isTrue);
    expect(worth(s(387, 387, days: 14), s(386, 386, days: 56)), isTrue, reason: 'its site fell behind');
    expect(worth(s(100, 100), s(98, 100, missing: 2)), isTrue);
    expect(worth(s(119, 119, px: 1600), s(119, 119, px: 800)), isTrue);
    expect(worth(s(119, 119), s(119, 119, broken: true)), isTrue);
    expect(worth(s(119, 119), s(119, 119), by: const VersionRanking(prefer: {'b'})), isTrue);
    expect(worth(s(300, 300), s(119, 119), by: const VersionRanking(avoid: {'b'})), isFalse);
  });

  group('probing pages', () {
    late HttpServer server;
    late Directory dir;
    setUp(() async {
      HttpOverrides.global = null;
      dir = await Directory.systemTemp.createTemp('hon-versions');
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((r) async {
        final w = int.tryParse(r.uri.pathSegments.first);
        if (w == null) {
          r.response.statusCode = 404;
        } else {
          r.response.headers.contentType = ContentType('image', 'png');
          r.response.add(img.encodePng(img.Image(width: w, height: w * 3)));
        }
        await r.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      await app.flush();
      dir.deleteSync(recursive: true);
    });

    test('one upright page says how wide they are; a copy none of whose pages load is broken', () async {
      final ok = PageSource('ok', 'http://127.0.0.1:${server.port}/900'), bad = PageSource('bad', 'http://127.0.0.1:${server.port}/x');
      final g = series('ok', 'T', numbers: [1, 2]);
      expect(await app.copies.probePages(ok, g), (px: 900, broken: false, slow: false));
      expect(ok.asked, ['c2.0#10'], reason: 'the middle chapter, a middle page');
      expect((await app.copies.probePages(bad, series('bad', 'T', numbers: [1]))).broken, isTrue);
      expect(bad.asked, ['c1.0#10', 'c1.0#5', 'c1.0#15']);
    });

    test('the pages of a title whose latest chapter is another uploader\'s in another size are as wide as the rest', () async {
      final site = PageSource('ok', 'http://127.0.0.1:${server.port}/1100')..wider = {'c271.0': 'http://127.0.0.1:${server.port}/1600'};
      expect((await app.copies.probePages(site, series('ok', 'T', numbers: upTo(271)), all: true)).px, 1100);
      expect(site.asked, ['c136.0#10', 'c68.0#10', 'c204.0#10']);
    });

    test('ranking for the best alone looks only at pages that could decide it, and past a best copy whose pages are gone', () async {
      final base = 'http://127.0.0.1:${server.port}';
      PageSource source(String id, String page, int chapters) => app.sources[id] = PageSource(id, '$base/$page')..full.add(series(id, 'T', numbers: upTo(chapters)));
      final a = source('a', '700', 9), b = source('b', '900', 9), c = source('c', '2000', 5), d = source('d', 'x', 12), e = source('e', '700', 9);
      final loader = CopyLoader(app.copies);
      addTearDown(loader.dispose);
      final ranked = await loader.rank([for (final s in [a, b, c, d, e]) s.full.single]);
      expect([for (final (g, _) in ranked) g.source], ['b', 'a', 'e', 'c', 'd']);
      expect([a.asked.length, b.asked.length, c.asked.length, d.asked.length, e.asked.length], [3, 3, 0, 3, 1]);
    });

    test('copies are ranked again only once one of them, or what counts as best, changed', () async {
      app.settings.set('versions.quality', false);
      for (final (id, n) in [('a', 9), ('b', 12), ('c', 5)]) {
        app.sources[id] = SeriesSource(id, id, [series(id, 'T', numbers: upTo(n))]);
      }
      Gallery hit(String id) => Gallery(source: id, id: 't', title: 'T', kind: 'series');
      final loader = CopyLoader(app.copies), gr = VersionGroup([hit('a'), hit('b'), hit('c')]);
      addTearDown(loader.dispose);
      List<String> best(Compared c) => [for (final (g, _) in c.ranked) g.source];
      await loader.fetch(gr.copies[0]);
      await loader.fetch(gr.copies[1]);
      final two = loader.compare(gr, partial: true)!;
      expect(best(two), ['b', 'a']);
      expect(identical(loader.compare(VersionGroup([...gr.copies]), partial: true), two), isTrue);
      await loader.fetch(gr.copies[2]);
      final three = loader.compare(gr, partial: true)!;
      expect(best(three), ['b', 'a', 'c']);
      app.settings.set('versions.prefer', 'c');
      app.settings.set('versions.avoid', 'b');
      expect(best(loader.compare(gr, partial: true)!), ['a', 'c', 'b']);
    });

    test('more pages are asked of the copies tied for best only, and told once; one copy per source', () async {
      final base = 'http://127.0.0.1:${server.port}';
      PageSource source(String id, int w, int chapters, {int copies = 1}) => app.sources[id] = PageSource(id, '$base/$w')
        ..full.addAll([for (var i = 0; i < copies; i++) Gallery(source: id, id: '$i', title: 'T', kind: 'series', chapters: series(id, 'T', numbers: upTo(chapters)).chapters)]);
      final a = source('a', 700, 9), b = source('b', 900, 9, copies: 2), c = source('c', 2000, 5);
      final loader = CopyLoader(app.copies);
      addTearDown(loader.dispose);
      final gr = VersionGroup([...a.full, ...b.full, ...c.full]);
      await loader.load(gr);
      expect([a.asked, b.asked, c.asked], [['c5.0#10'], ['c5.0#10', 'c5.0#10'], ['c3.0#10']]);
      expect(loader.compare(gr)!.measuring, isTrue);
      var told = 0;
      final done = Completer<void>();
      loader.addListener(() {
        told++;
        if (!loader.compare(gr)!.measuring && !done.isCompleted) done.complete();
      });
      await done.future;
      await pumpEventQueue();
      expect(told, 1);
      final cmp = loader.compare(gr)!;
      expect([for (final (g, s) in cmp.ranked) (g.key, s.px)], [('b:0', 900), ('a:0', 700), ('c:0', 2000)]);
      expect([for (final (g, _) in loader.compare(gr, keep: 'b:1')!.ranked) g.key], ['b:0', 'b:1', 'a:0', 'c:0']);
      expect([a.asked.length, b.asked.length, c.asked.length], [3, 4, 1], reason: 'the second copy on b is never shown');
    });
  });

  testWidgets('an all-sources search names the most complete copy of a title several sources have', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false); // pages go through the disk cache: probed in a plain test below
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final b = app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling (Official)', numbers: upTo(120, skip: {7}))]);
    app.sources['c'] = SeriesSource('c', 'Gamma', [series('c', 'Something else', numbers: upTo(3))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(a.details, ['solo-leveling']);
    expect(b.details, ['solo-leveling-(official)']);
    expect(find.text('Best versions'), findsOneWidget);
    expect(copyOf('Beta', '119 chapters'), findsOneWidget);
    expect(copyOf('Beta', '1 missing'), findsOneWidget);
    expect(copyOf('Alpha'), findsNothing, reason: 'the others fold away');
    await t.tap(find.text('1 other source'));
    await t.pumpAndSettle();
    expect(copyOf('Alpha', '80'), findsOneWidget);
    expect(copyOf('Gamma'), findsNothing, reason: 'one source only: nothing to compare');

    app.settings.set('versions.show', false);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with adult content hidden, an all-sources search and Compare sources never ask an adult-only source', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final x = app.sources['x'] = SeriesSource('x', 'Xeno', [series('x', 'Solo Leveling', numbers: upTo(90))]);
    app.settings.adultSource = (id) => id == 'x';
    Future<void> search(Key key) async {
      await t.pumpWidget(MaterialApp(home: SearchScreen(key: key, initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
      await t.pumpAndSettle();
    }

    await search(const Key('shown'));
    expect(x.details, isNotEmpty);
    expect(find.textContaining('left out'), findsNothing);

    x.details.clear();
    app.settings.set('bl.adult', 'hide');
    await search(const Key('hidden'));
    expect(find.text('Alpha'), findsWidgets);
    expect(find.text('Xeno'), findsNothing);
    expect(find.text('1 adult source left out'), findsOneWidget);
    expect([for (final s in app.copies.searched) s.id], isNot(contains('x')));
    expect(x.details, isEmpty);
    expect(a.details, isNotEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('another language\'s copies get their own row: the first row\'s best is in the language searched', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    Gallery es(String src, int n) => series(src, 'Solo Leveling: subiendo de nivel solo', alt: 'Solo Leveling', numbers: upTo(n), lang: 'es-419');
    app.sources['c'] = SeriesSource('c', 'Gamma', [es('c', 150)]);
    app.sources['d'] = SeriesSource('d', 'Delta', [es('d', 90)]);
    app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(100))]);
    app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(120))]);
    final many = series('e', 'Solo Leveling', numbers: upTo(50))
      ..chapters.addAll([for (var i = 1; i <= 140; i++) Chapter(id: 'ru$i', title: '', number: i.toDouble(), language: 'ru')]);
    app.sources['e'] = SeriesSource('e', 'Epsilon', [many]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'Solo Leveling')))));
    await t.pumpAndSettle();
    expect([for (final e in find.byType(BestCard).evaluate()) copyTexts(e).skip(1).take(2).join(' | ')],
        ['Beta · EN | 120 chapters · ', 'Gamma · ES | 150 chapters · ']);
    expect(find.text('2 other sources'), findsOneWidget, reason: 'Alpha and Epsilon');
    expect(find.text('1 other source'), findsOneWidget, reason: 'Delta');
    await t.tap(find.text('2 other sources'));
    await t.pumpAndSettle();
    expect(copyOf('Epsilon', '50'), findsOneWidget, reason: 'its Russian chapters count in no English row');
    expect(copyOf('Delta'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a slow source doesn\'t hold up the rest: its copy joins when it comes; a second search asks no source again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final a = app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    final b = app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(120))]);
    final slow = app.sources['c'] = SlowSource('c', 'Gamma', [series('c', 'Solo Leveling', numbers: upTo(200))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(copyOf('Beta', '120 chapters'), findsOneWidget, reason: 'shown before Gamma answers');
    expect(find.text('2 of 3 sources in'), findsOneWidget);
    await t.tap(find.text('2 of 3 sources in'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Loading…'), findsOneWidget);

    slow.gate.complete();
    await t.pumpAndSettle();
    expect(copyOf('Gamma', '200 chapters'), findsOneWidget, reason: 'now the best');
    expect(find.text('Loading…'), findsNothing);
    expect(find.text('2 other sources'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    expect(copyOf('Gamma', '200 chapters'), findsOneWidget);
    expect((a.details.length, b.details.length, slow.details.length), (1, 1, 1), reason: 'series pages from minutes ago are reused');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  test('dates are told in the largest unit that still says something', () {
    String ago(int days) => timeAgo(DateTime.now().subtract(Duration(days: days, minutes: 1)));
    expect([ago(1), ago(13), ago(14), ago(60), ago(61), ago(365), ago(729), ago(740), ago(1100)],
        ['yesterday', '13 days ago', '2 weeks ago', '8 weeks ago', '2 months ago', '12 months ago', '23 months ago', '2 years ago', '3 years ago']);
  });

  testWidgets('a copy the filters blur or dim is blurred, unnamed until a tap, or dimmed', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings
      ..set('versions.quality', false)
      ..set('grid.badgeLibrary', false);
    for (final id in ['a', 'b']) {
      app.sources[id] = SeriesSource(id, 'Site $id', [series(id, 'Solo Leveling', numbers: upTo(id == 'a' ? 20 : 10))..tags.add(Tag.parse('tag:gore'))]);
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    final card = find.byType(BestCard);
    Finder within(Finder f) => find.descendant(of: card, matching: f);
    expect(within(find.text('Solo Leveling')), findsOneWidget);
    expect(within(find.byType(ImageFiltered)), findsNothing);

    app.settings.rules = [BlRule(field: BlField.tag, pattern: 'gore', action: BlAction.dim)];
    await t.pumpAndSettle();
    expect(t.widget<Opacity>(within(find.byType(Opacity)).first).opacity, .3);

    app.settings.rules = [BlRule(field: BlField.tag, pattern: 'gore', action: BlAction.blur)];
    await t.pumpAndSettle();
    expect(within(find.byType(ImageFiltered)), findsOneWidget);
    expect(within(find.text('Solo Leveling')), findsNothing);
    await t.tap(within(find.text('Blurred by your filters')));
    await t.pumpAndSettle();
    expect(within(find.text('Solo Leveling')), findsOneWidget);
    expect(within(find.byType(ImageFiltered)), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an opened title shows the next best five, then all; the order is picked on the spot', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 1600), style: 'material');
    app.settings.set('versions.quality', false);
    for (var i = 1; i <= 9; i++) {
      app.sources['s$i'] = SeriesSource('s$i', 'Site $i', [series('s$i', 'Solo Leveling', numbers: upTo(100 - i), last: DateTime.utc(2025, 1, 1 + i))]);
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    List<String> lines() => [for (final e in find.byType(CopyLine).evaluate()) (e.widget as CopyLine).copy.gallery.source];
    expect(copyOf('Site 1', '99 chapters'), findsOneWidget);
    expect(lines(), isEmpty);
    await t.tap(find.text('8 other sources'));
    await t.pumpAndSettle();
    expect(lines(), ['s2', 's3', 's4', 's5', 's6']);
    await t.tap(find.text('All 8 sources'));
    await t.pumpAndSettle();
    expect(lines(), ['s2', 's3', 's4', 's5', 's6', 's7', 's8', 's9']);
    expect(find.text('All 8 sources'), findsNothing);

    await t.tap(find.text('Most chapters'));
    await t.pumpAndSettle();
    expect(find.text('Largest pages'), findsNothing, reason: 'page sizes aren\'t compared');
    await t.tap(find.text('Newest'));
    await t.pumpAndSettle();
    expect(app.settings.s('versions.rank'), 'fresh');
    expect(copyOf('Site 9', '91 chapters'), findsOneWidget);
    expect(lines().first, 's8');
    await t.tap(find.text('8 other sources'));
    await t.pumpAndSettle();
    expect(lines(), isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title\'s row is there before any of its copies has loaded', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final slow = [
      for (final (id, n) in [('a', 80), ('b', 120)]) SlowSource(id, id.toUpperCase(), [series(id, 'Solo Leveling', numbers: upTo(n))]),
    ];
    for (final s in slow) {
      app.sources[s.id] = s;
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.descendant(of: find.byType(BestCard), matching: find.text('Solo Leveling')), findsOneWidget);
    expect(find.text('Comparing…'), findsOneWidget);
    expect(find.text('0 of 2 sources in'), findsOneWidget);
    final height = t.getSize(find.byType(BestCard)).height;
    for (final s in slow) {
      s.gate.complete();
    }
    await t.pumpAndSettle();
    expect(copyOf('B', '120 chapters'), findsOneWidget);
    expect(find.text('Comparing…'), findsNothing);
    expect(find.text('1 other source'), findsOneWidget);
    expect(t.getSize(find.byType(BestCard)).height, height, reason: 'nothing under it moves');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size) in [('touch', const Size(390, 844)), ('desktop', const Size(1400, 860))]) {
    testWidgets('fewer series pages load while the results are scrolled ($layout)', (t) async {
      await start(t, layout: layout, size: size);
      app.settings.set('versions.quality', false);
      final sites = [for (var i = 0; i < 90; i++) AskedSource('s$i', 'Site $i', [series('s$i', 'Other $i', numbers: upTo(3))])];
      app.sources
        ..clear()
        ..addAll({for (final s in sites) s.id: s});
      int opened() => sites.where((s) => s.asked).length;
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'other')))));
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final before = opened();
      expect(before, inInclusiveRange(20, 60));
      final finger = await t.startGesture(Offset(size.width / 3, size.height * .8));
      for (var i = 0; i < 4; i++) {
        await finger.moveBy(const Offset(0, -40));
        await t.pump(const Duration(milliseconds: 20));
      }
      for (final s in sites.where((s) => s.asked).toList()) {
        s.gate.complete();
      }
      await t.pump(const Duration(milliseconds: 50));
      await t.pump(const Duration(milliseconds: 50));
      final during = opened() - before;
      expect(during, inInclusiveRange(1, before ~/ 2));
      await finger.up();
      await t.pump(const Duration(milliseconds: 1500));
      await t.pump(const Duration(milliseconds: 50));
      expect(opened() - before, greaterThan(during));
      for (final s in sites.where((s) => !s.gate.isCompleted)) {
        s.gate.complete();
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });
  }

  testWidgets("opening one Best versions row rebuilds that row alone, not the other titles' rows or the sources' cards", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 2000), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false);
    for (final id in ['a', 'b', 'c']) {
      app.sources[id] = SeriesSource(id, id.toUpperCase(), [series(id, 'Solo Leveling', numbers: upTo(10)), series(id, 'Omniscient Reader', numbers: upTo(5))]);
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'x')))));
    await t.pumpAndSettle();
    expect(find.text('Solo Leveling'), findsWidgets);
    expect(find.text('Omniscient Reader'), findsWidgets);
    final built = <String>[];
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case BestCard(:final row)) built.add('row ${row.head.title}');
      if (e.widget case GalleryCard(:final gallery)) built.add('card ${gallery.title}');
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final solo = find.ancestor(of: find.text('Solo Leveling').first, matching: find.byType(BestCard));
    await t.tap(find.descendant(of: solo, matching: find.text('2 other sources')));
    await t.pumpAndSettle();
    expect(copyOf('B', '10'), findsOneWidget, reason: 'the row opened');
    expect(built.where((b) => !b.contains('Solo Leveling')), isEmpty, reason: '$built');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('“Not the same title” keeps a copy apart, with Undo, and Settings joins them again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.sources['a'] = SeriesSource('a', 'Alpha', [series('a', 'Solo Leveling', numbers: upTo(80))]);
    app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(10))]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')))));
    await t.pumpAndSettle();
    await t.longPress(copyOf('Alpha', '80 chapters'));
    await t.pumpAndSettle();
    await t.tap(find.text('Not the same title'));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsNothing);
    expect(app.settings.versionsApart, {'a:solo-leveling|b:solo-leveling'});
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsOneWidget);
    expect(app.settings.versionsApart, isEmpty);
    // The search would start comparing page quality again, which Search's defaults turn on.
    await t.pumpWidget(const SizedBox());

    app.settings.versionsApart = {'a:solo-leveling|b:solo-leveling'};
    app.settings.resetGroup('Search');
    expect(app.settings.versionsApart, isEmpty, reason: 'resetting Search joins them too');
  });

  testWidgets('copies named differently in search results group by the alternative titles on their series pages', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // English and Spanish copies: the grouping across names is what's checked
    app.sources['wc'] = SiteLike('wc', 'Weeb Central', [
      series('wc', "So I'm a Spider, So What", alt: 'Kumo Desu ga, Nani ka?', numbers: upTo(131)),
      series('wc', "So I'm a Spider, So What - The Daily Lives of the Kumoko Sisters", alt: 'Kumo Desu ga Nani ka? Daily Life of the Four Spider Sisters', numbers: upTo(102)),
    ]);
    app.sources['lc'] = SiteLike('lc', 'LeerCapitulo', [
      series('lc', 'Kumo Desu ga, Nani ka?', numbers: upTo(170), lang: 'es'),
      series('lc', 'Kumo Desu ga, Nani ka? Daily Life of the Four Spider Sisters', numbers: upTo(101), lang: 'es'),
    ]);
    app.sources['at'] = SiteLike('at', 'Atsumaru', [
      series('at', 'So I’m a Spider, So What?: The Daily Lives of the Kumoko Sisters', alt: 'Kumo Desu ga, Nani ka?: Daily Life of the Four Spider Sisters', numbers: upTo(102)),
    ]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'kumo desu ga nani ka')))));
    await t.pumpAndSettle();
    expect(copyOf('LeerCapitulo', '170 chapters'), findsOneWidget);
    await t.tap(find.text('1 other source'));
    await t.pumpAndSettle();
    expect(copyOf('Weeb Central', '131'), findsOneWidget, reason: 'the main series, not the spin-off');
    expect(find.text('2 other sources'), findsOneWidget, reason: 'the spin-off: its own group of three');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('“invincible at the start”: three sites, three names, one title', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // English and Spanish copies: the grouping across names is what's checked
    app.sources['wt'] = SiteLike('wt', 'WebtoonClub', [series('wt', 'Invincible at the Start', alt: 'Already Invincible at the Beginning', numbers: upTo(121))]);
    app.sources['ms'] = SiteLike('ms', 'ManhwaShot', [series('ms', 'Invencible desde el principio', alt: 'Invincible at the Start', numbers: upTo(122), lang: 'es')]);
    app.sources['mb'] = SiteLike('mb', 'Manga Ball', [series('mb', 'Off to an Invincible Start', alt: 'Already Invincible at the Beginning', numbers: upTo(172))], loose: true);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'invincible at the start')))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsOneWidget);
    expect(copyOf('Manga Ball', '172 chapters'), findsOneWidget);
    expect(find.text('2 other sources'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Compare sources also searches the alternative title where the main one finds nothing', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final mine = series('wc', "So I'm a Spider, So What", alt: 'Kumo Desu ga, Nani ka?', numbers: upTo(131));
    app.sources['wc'] = SiteLike('wc', 'Weeb Central', [mine]);
    final lc = app.sources['lc'] = SiteLike('lc', 'LeerCapitulo', [series('lc', 'Kumo Desu ga, Nani ka?', numbers: upTo(170))]);
    app.shelf.add(mine);
    await t.pumpWidget(MaterialApp(home: VersionsScreen(Gallery(source: 'wc', id: mine.id, title: mine.title, kind: 'series'))));
    await t.pumpAndSettle();
    expect(lc.searched, ["So I'm a Spider, So What", 'Kumo Desu ga, Nani ka?']);
    expect(find.text('Move here'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  // Under the reader, every series page that came in rebuilt the whole list: the reader's
  // first seconds lagged until the last source answered.
  testWidgets('a page opened over the search leaves it one source to ask at a time, until it shows again', (t) async {
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings.set('theme.motion', 'off');
    app.copies.atOnce = 3;
    final sites = [for (var i = 0; i < 9; i++) SlowSearch('s$i')];
    for (final x in sites) {
      app.sources[x.id] = x;
    }
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'Kumo desu ga')))));
    await t.pump();
    int asked() => sites.where((x) => x.asked).length;
    expect(asked(), 3);

    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pumpAndSettle();
    for (final x in sites.where((x) => x.asked).toList()) {
      x.gate.complete();
    }
    await t.pump();
    expect(asked(), 4);

    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(asked(), 6);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('series pages that come in while the search is covered rebuild it only once it shows', (t) async {
    final gate = Completer<void>();
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings.set('theme.motion', 'off');
    for (final id in ['a', 'b']) {
      app.sources[id] = GatedSeries(id, gate);
    }
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'Kumo desu ga')))));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byTooltip('Comparing sources…'), findsWidgets);

    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pumpAndSettle();
    gate.complete();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
    expect(find.byTooltip('Comparing sources…', skipOffstage: false), findsWidgets, reason: 'not rebuilt while covered');

    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(find.byTooltip('Comparing sources…'), findsNothing, reason: 'brought up to date once it shows');
    await t.pumpWidget(const SizedBox());
  });
}
