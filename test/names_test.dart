import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/copies.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/names.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/search_session.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart' show FeedTab;
import 'package:hon/core/versions.dart' show CopyFacts, groupVersions, titleKey;
import 'package:hon/extensions/protocol.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'best_versions_test.dart' show SiteLike, series, upTo;
import 'browse_test.dart' show HeldSource;
import 'favorites_test.dart' show start;
import 'support/copies.dart';

// What MangaDex's API answered for this series on 2026-12-18: its main title is the romanized
// Korean one, and every other name comes with its language.
const _mdNames = [
  AltName('Academy eseo Saranamgi', 'ko-ro'),
  AltName('아카데미에서 살아남기', 'ko'),
  AltName("The Extra's Academy Survival Guide", 'en'),
  AltName('How to Survive at the Academy', 'en'),
  AltName('Surviving the Academy', 'en'),
  AltName('O guia de sobrevivência do extra da academia', 'pt-br'),
  AltName('O guia de sobrevivência do figurante da academia', 'pt-br'),
  AltName('Guía de supervivencia del extra de la academia', 'es-la'),
  AltName('Przewodnik przetrwania w Akademii', 'pl'),
  AltName('Hướng dẫn sinh tồn trong học viện', 'vi'),
  AltName('モブ悪役がアカデミーで生き残るには', 'ja'),
  AltName('三流反派的学院生存记', 'zh'),
  AltName('三流反派的學院生存記', 'zh-hk'),
  AltName('Руководство по выживанию в Академии', 'ru'),
  AltName('Как выжить в Академии', 'ru'),
];

Gallery _onMangaDex({int chapters = 60}) =>
    series('md', 'Academy eseo Saranamgi', alt: '아카데미에서 살아남기', numbers: upTo(chapters))..names = _mdNames;

String? _nth(NameList n, List<String> languages, int count) {
  final asked = <String>{};
  String? name;
  for (var i = 0; i < count; i++) {
    name = n.next(languages, asked);
    if (name == null) return null;
    asked.add(titleKey(name));
  }
  return name;
}

void main() {
  group('which name a source is asked for next', () {
    test('a site in Spanish: the title, then its Spanish name, then English ones', () {
      final n = NameList(_onMangaDex());
      expect(_nth(n, ['es'], 1), 'Academy eseo Saranamgi');
      expect(_nth(n, ['es'], 2), 'Guía de supervivencia del extra de la academia');
      expect(_nth(n, ['es'], 3), "The Extra's Academy Survival Guide");
    });

    test('a site in Korean gets the Korean name second', () {
      expect(_nth(NameList(_onMangaDex()), ['ko'], 2), '아카데미에서 살아남기');
    });

    List<String> everything(NameList n, List<String> languages, [Set<String> searched = const {}]) {
      final asked = {...searched}, got = <String>[];
      for (String? x; (x = n.next(languages, asked)) != null;) {
        got.add(x!);
        asked.add(titleKey(x));
      }
      return got;
    }

    test('a site is asked once per language, never in a script or language it doesn\'t use', () {
      expect(everything(NameList(_onMangaDex()), ['en']), ['Academy eseo Saranamgi', "The Extra's Academy Survival Guide"]);
      expect(everything(NameList(_onMangaDex()), ['es']),
          ['Academy eseo Saranamgi', 'Guía de supervivencia del extra de la academia', "The Extra's Academy Survival Guide"]);
    });

    test('a search already made in a language counts: the English one typed, the romanized title', () {
      final n = NameList(_onMangaDex());
      expect(everything(n, ['en'], {titleKey("The Extra's Academy Survival Guide")}), ['Academy eseo Saranamgi']);
      expect(everything(n, ['en'], {titleKey("The Extra's Academy Survival Guide"), titleKey('Academy eseo Saranamgi')}), isEmpty,
          reason: 'not "How to Survive at the Academy" too');
    });

    test('a copy\'s names are asked for only when their language is known; the first title\'s always', () {
      final n = NameList(series('a', "The Extra's Academy Survival Guide", alt: 'Academy eseo Saranamgi'));
      n.learn(series('b', 'The Extras Academy Survival Guide', alt: 'Some Other Work'));
      n.learn(series('c', 'Guía de supervivencia del extra de la academia'), lang: 'es');
      expect(everything(n, ['es']),
          ["The Extra's Academy Survival Guide", 'Guía de supervivencia del extra de la academia', 'Academy eseo Saranamgi']);
      final only = NameList(series('a', "The Extra's Academy Survival Guide"))..learn(series('b', 'The Extras Academy Survival Guide', alt: 'Some Other Work'));
      expect(everything(only, ['en']), ["The Extra's Academy Survival Guide"]);
    });

    test('a copy is the title by any of its names, and only in the same edition', () {
      final n = NameList(_onMangaDex());
      expect(n.matches(series('es', 'Guía de supervivencia del extra de la academia')), isTrue);
      expect(n.matches(series('x', "The Extra's Academy Survival Guide (Novel)")), isFalse);
      expect(n.matches(series('x', 'Solo Leveling')), isFalse);
    });
  });

  test('an extension\'s altTitles: strings or { title, lang }, deduplicated, the first shown when there is no altTitle', () {
    final g = itemToGallery({
      'id': '1',
      'title': 'Academy eseo Saranamgi',
      'altTitles': [
        {'title': '아카데미에서 살아남기', 'lang': 'ko'},
        'Surviving the Academy',
        'surviving the academy',
        42,
        {'lang': 'en'},
      ],
    }, 'md');
    expect([for (final n in g.names) (n.title, n.lang)], [('아카데미에서 살아남기', 'ko'), ('Surviving the Academy', '')]);
    expect(g.titleAlt, '아카데미에서 살아남기');
  });

  test('a source whose search fails is asked no other name', () async {
    final dir = await Directory.systemTemp.createTemp('hon-names');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.sources.clear();
    final mine = _onMangaDex();
    app.sources['md'] = SiteLike('md', 'MangaDex', [mine]);
    final down = app.sources['down'] = _Down();
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final search = NameSearch.title(app.copies, loader, mine, changed: () {})..askAll([down]);
    await search.done;
    expect(down.searched, ['Academy eseo Saranamgi']);
  });

  test('a result that matched none of the names is checked again once a copy brings in another', () async {
    final dir = await Directory.systemTemp.createTemp('hon-names');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.sources.clear();
    final seed = series('a', 'Solo Leveling'), korean = series('c', 'Only I Level Up'), bridge = series('b', 'Solo Leveling')..names = const [AltName('Only I Level Up', 'en')];
    app.sources['a'] = SiteLike('a', 'A', [seed]);
    app.sources['b'] = SiteLike('b', 'B', [bridge]);
    final c = app.sources['c'] = SiteLike('c', 'C', [korean]);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    loader.fetched[seed.key] = seed;
    final other = NameSearch.search(app.copies, loader, 'Solo Leveling', changed: () {});
    addTearDown(other.stop);
    // C's result comes before B's, whose other name is the one C lists it under.
    for (final (id, g) in [('a', seed), ('c', korean), ('b', bridge)]) {
      other.update({id: [(g, CopyFacts(g))]});
    }
    await pumpEventQueue();
    expect(c.searched, isEmpty, reason: 'it has the title, under the name B brought in');
  });

  test('Compare sources finds a copy through names another copy brought in', () async {
    final dir = await Directory.systemTemp.createTemp('hon-names');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.sources.clear();
    final mine = series('es', 'Guía de supervivencia del extra de la academia', numbers: upTo(120), lang: 'es');
    app.sources['es'] = SiteLike('es', 'Spanish site', [mine], langs: ['es']);
    app.sources['md'] = SiteLike('md', 'MangaDex', [_onMangaDex()]);
    final en = app.sources['en'] = SiteLike('en', 'English site', [series('en', "The Extra's Academy Survival Guide", numbers: upTo(140))], langs: ['en']);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final search = NameSearch.title(app.copies, loader, mine, changed: () {})..askAll([for (final s in app.sources.values) if (s.id != mine.source) s]);
    await search.done;
    final r = search.results;
    final group = groupVersions({mine.source: [mine], ...r}).firstWhere((gr) => gr.copies.any((c) => c.key == mine.key));
    expect(group.copies.map((g) => g.source).toSet(), {'es', 'md', 'en'});
    expect(en.searched.length, lessThanOrEqualTo(3), reason: 'the most names one source is asked');
  });

  test('Compare sources asks a site again by a name another copy brought in without waiting for the slowest site', () async {
    final dir = await Directory.systemTemp.createTemp('hon-names');
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.sources.clear();
    app.copies.atOnce = 4;
    final mine = series('es', 'Guía de supervivencia del extra de la academia', numbers: upTo(120), lang: 'es');
    app.sources['es'] = SiteLike('es', 'Spanish site', [mine], langs: ['es']);
    app.sources['md'] = SiteLike('md', 'MangaDex', [_onMangaDex()]);
    app.sources['en'] = SiteLike('en', 'English site', [series('en', "The Extra's Academy Survival Guide", numbers: upTo(140))], langs: ['en']);
    final held = <Completer<void>>[];
    app.sources['slow'] = HeldSource('slow', held);
    final loader = CopyLoader(app.copies);
    addTearDown(loader.dispose);
    final search = NameSearch.title(app.copies, loader, mine, changed: () {})
      ..askAll([for (final s in app.sources.values) if (s.id != mine.source) s]);
    addTearDown(search.stop);
    await pumpEventQueue();
    expect(held.where((c) => !c.isCompleted), isNotEmpty, reason: 'the slow site still searching');
    expect(search.found['en'], isNotEmpty, reason: 'found by the English name MangaDex brought in');
    var finished = false;
    unawaited(search.done.then((_) => finished = true));
    while (!finished) {
      for (final c in [...held.where((c) => !c.isCompleted)]) {
        c.complete();
      }
      await pumpEventQueue();
    }
  });

  testWidgets('an all-sources search by one name finds the copies listed under others', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // one Spanish copy: what's checked is that it's found
    app.sources['md'] = SiteLike('md', 'MangaDex', [_onMangaDex()]);
    final es = app.sources['es'] = SiteLike('es', 'Spanish site', [series('es', 'Guía de supervivencia del extra de la academia', numbers: upTo(120), lang: 'es')], langs: ['es']);
    final other = app.sources['ot'] = SiteLike('ot', 'Other site', [series('ot', 'Solo Leveling', numbers: upTo(200))], langs: ['en']);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: "The Extra's Academy Survival Guide")))));
    await t.pumpAndSettle();
    expect(find.text('Best versions'), findsOneWidget);
    expect(copyOf('Spanish site', '120 chapters'), findsOneWidget);
    expect(es.searched, ["The Extra's Academy Survival Guide", 'Academy eseo Saranamgi', 'Guía de supervivencia del extra de la academia']);
    expect(other.searched, ["The Extra's Academy Survival Guide", 'Academy eseo Saranamgi'],
        reason: 'asked in English already: not in another English name');
    await t.pumpWidget(const SizedBox());
  });

  group('a search with a typo, or part of a name', () {
    const typed = "The Extra's Academi Survival Guide";
    late SiteLike es, en, ko;
    Future<SearchSession> search(String query, {List<Gallery> more = const [], bool slow = false, bool one = false}) async {
      final dir = await Directory.systemTemp.createTemp('hon-names');
      addTearDown(() => dir.delete(recursive: true));
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
      app.settings.set('versions.quality', false);
      app.sources
        ..clear()
        // Sites whose own search forgives the typo.
        ..['md'] = _Forgiving('md', 'MangaDex', [_onMangaDex(), for (final g in more) series('md', g.title)])
        ..['at'] = _Forgiving('at', 'Atsumaru', [series('at', "The Extra's Academy Survival Guide", numbers: upTo(60)), for (final g in more) series('at', g.title)])
        ..['es'] = es = SiteLike('es', 'Spanish site', [series('es', 'Guía de supervivencia del extra de la academia', numbers: upTo(60), lang: 'es')], langs: ['es'])
        ..['en'] = en = SiteLike('en', 'English site', [series('en', "The Extra's Academy Survival Guide", numbers: upTo(60))], langs: ['en'])
        ..['ko'] = ko = SiteLike('ko', 'Another site', const [], langs: ['en']);
      if (one) app.sources.remove('at');
      if (slow) {
        for (final id in ['w', 'x', 'y']) {
          app.sources[id] = _Late(id, id, const [], Completer<void>());
        }
      }
      final s = SearchSession([...app.sources.values], SearchQuery(text: query),
          settings: app.settings, library: app.library, copies: app.copies, batch: Duration.zero, away: false)..start();
      addTearDown(s.dispose);
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
      return s;
    }

    Set<String> found(SearchSession s) => {for (final k in s.bestRows) for (final g in s.row(k)!.whole.copies) g.source};

    test('a letter wrong: the sites that found nothing are asked by the names of the one title meant', () async {
      final s = await search(typed);
      expect(found(s), {'md', 'at', 'es', 'en'});
      expect(es.searched, contains('Guía de supervivencia del extra de la academia'));
      expect(s.status, isNull);
    });

    test('only one site finds the title: the others are asked by its names, so it still gets its row', () async {
      final s = await search(typed, one: true);
      expect(found(s), {'md', 'es', 'en'});
      expect(s.status, isNull);
    });

    test('only one site finds anything, two titles as close: no site is asked again', () async {
      final s = await search('Demn Academy', one: true, more: [series('', 'Demon Academy'), series('', 'Damn Academy')]);
      expect(s.bestRows, isEmpty);
      expect(es.searched, ['Demn Academy']);
    });

    test('several titles as close: no site is asked again', () async {
      final s = await search('Academi', more: [series('', 'Demon Academy')]);
      expect(s.bestRows.length, 2);
      expect([...es.searched, ...en.searched, ...ko.searched], ['Academi', 'Academi', 'Academi']);
    });

    test('part of the name: a site that found nothing by it is not asked in that language again', () async {
      await search('Academy Survival Guide');
      expect(ko.searched, ['Academy Survival Guide', 'Academy eseo Saranamgi']);
      expect(es.searched, contains('Guía de supervivencia del extra de la academia'));
    });

    test('while most sources are still searching no title is taken for the one meant', () async {
      await search(typed, slow: true);
      expect(es.searched, [typed]);
    });
  });

  group('the search under other names waits for no slow source', () {
    const title = "The Extra's Academy Survival Guide";
    Future<void> frames(WidgetTester t) async {
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<SiteLike> spanish(String id, String name, Completer<void>? gate) async {
      final pages = [series(id, 'Guía de supervivencia del extra de la academia', numbers: upTo(120), lang: 'es')];
      return app.sources[id] = gate == null ? SiteLike(id, name, pages, langs: ['es']) : _Late(id, name, pages, gate, langs: ['es']);
    }

    testWidgets('one that never answers holds up nothing', (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
      app.settings.set('versions.quality', false);
      app.settings.set('versions.byLanguage', false); // one Spanish copy: what's checked is that it's found
      app.sources['md'] = SiteLike('md', 'MangaDex', [_onMangaDex()]);
      final es = await spanish('es', 'Spanish site', null);
      await spanish('stuck', 'Stuck site', Completer<void>());
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: title)))));
      await frames(t);
      expect(copyOf('Spanish site', '120 chapters'), findsOneWidget);
      expect(es.searched, [title, 'Academy eseo Saranamgi', 'Guía de supervivencia del extra de la academia']);
      expect(find.byTooltip('Comparing sources…'), findsOneWidget, reason: 'one source is still searching');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('one that answers after the others is asked by name too', (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
      app.settings.set('versions.quality', false);
      app.settings.set('versions.byLanguage', false); // one Spanish copy: what's checked is that it's found
      app.sources['md'] = SiteLike('md', 'MangaDex', [_onMangaDex()]);
      await spanish('es', 'Spanish site', null);
      final gate = Completer<void>();
      final late = await spanish('late', 'Late site', gate);
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: title)))));
      await frames(t);
      gate.complete();
      await frames(t);
      expect(late.searched, [title, 'Academy eseo Saranamgi', 'Guía de supervivencia del extra de la academia']);
      expect(find.byTooltip('Comparing sources…'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  });

  testWidgets('the waiting row stays put while sources answer one by one', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    app.settings.set('versions.byLanguage', false); // one Spanish copy: what's checked is that it's found
    final gates = [for (var i = 0; i < 5; i++) Completer<void>()];
    for (final (i, g) in gates.indexed) {
      app.sources['s$i'] = _Late('s$i', 'Site $i', [series('s$i', 'Solo Leveling', numbers: upTo(10 + i))], g);
    }
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'Solo Leveling')))));
    bool shown() => find.byTooltip('Comparing sources…').evaluate().isNotEmpty || find.text('Searching under its other names…').evaluate().isNotEmpty;
    final seen = <bool>[];
    for (final g in gates) {
      g.complete();
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 16));
        if (find.text('Best versions').evaluate().isNotEmpty) seen.add(shown());
      }
    }
    await t.pump(const Duration(milliseconds: 100));
    // The last answer comes in when its batch ends, and the series page it opens in the frame after.
    await t.pump();
    seen.add(shown());
    expect(seen, isNotEmpty);
    expect(seen.last, isFalse, reason: 'gone once every source answered');
    final firstGone = seen.indexOf(false);
    expect(seen.skip(firstGone), everyElement(isFalse), reason: 'once gone it stays gone: $seen');
    await t.pumpWidget(const SizedBox());
  });
}

/// A site whose searches answer once [gate] opens.
class _Late extends SiteLike {
  _Late(super.id, super.name, super.pages, this.gate, {super.langs});
  final Completer<void> gate;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    await gate.future;
    return super.search(q, cursor: cursor, stop: stop);
  }
}

/// A site whose search finds its titles however they're typed.
class _Forgiving extends SiteLike {
  _Forgiving(super.id, super.name, super.pages) : super(loose: true);
}

/// Answers every search the way a site behind a browser check does.
class _Down extends Source {
  final searched = <String>[];
  @override
  String get id => 'down';
  @override
  String get name => 'Down';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searched.add(q.text);
    throw SourceException('down.example asks to check the browser first');
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
