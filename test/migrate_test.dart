import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/migrate.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'best_versions_test.dart' show SeriesSource, series, upTo;
import 'favorites_test.dart' show start;

void main() {
  group('migrate', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hon-migrate');
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    });
    tearDown(() async {
      await app.flush();
      dir.deleteSync(recursive: true);
    });

    test('keeps categories and date added, moves progress by chapter number, copies reading settings; Undo puts it all back', () async {
      final from = series('a', 'Solo Leveling', numbers: upTo(5));
      final to = series('b', 'Solo Leveling', numbers: [...upTo(3), 3.5, 4, 6]);
      final cat = app.shelf.addCategory('Reading');
      app.shelf.add(from, categories: [cat.id]);
      final added = app.shelf[from.seriesKey]!.added;
      Gallery ch(Gallery s, int i) => s.chapterOf(s.chapters[i])..pages = 10;
      app.history
        ..record(ch(from, 0), 9) // finished
        ..record(ch(from, 1), 4) // halfway
        ..record(ch(from, 4), 2); // chapter 5: not on b
      app.settings
        ..setChapterFilter(from.seriesKey, const ChapterFilter(languages: {'en'}))
        ..setSeriesMode(from.seriesKey, 'rtl');

      final m = await migrate(from, to, history: app.history, shelf: app.shelf, settings: app.settings);
      expect((m.moved, m.unmatched), (2, 1));
      expect(app.shelf.entries.keys, [to.seriesKey]);
      expect(app.shelf[to.seriesKey]!.categories, [cat.id]);
      expect(app.shelf[to.seriesKey]!.added, added);
      final h = (await app.history.everything());
      expect(h['b:solo-leveling#c1.0']!.marked, isTrue, reason: 'read to the end there: read here');
      expect((h['b:solo-leveling#c2.0']!.page, h['b:solo-leveling#c2.0']!.marked), (4, false));
      expect(h['a:solo-leveling#c1.0'], isNotNull, reason: 'the old progress stays');
      expect(app.settings.chapterFilterFor(to.seriesKey).languages, {'en'});
      expect(app.settings.seriesMode(to.seriesKey), 'rtl');

      m.undo();
      expect(app.shelf.entries.keys, [from.seriesKey]);
      expect(app.shelf[from.seriesKey]!.categories, [cat.id]);
      expect((await app.history.everything()).keys.where((k) => k.startsWith('b:')), isEmpty);
      expect(app.settings.hasChapterFilter(to.seriesKey), isFalse);
      expect(app.settings.seriesMode(to.seriesKey), isNull);
    });

    test('a chapter read before and being read again moves as read, still on History\'s list', () async {
      final from = series('a', 'T', numbers: upTo(2)), to = series('b', 'T', numbers: upTo(2));
      app.shelf.add(from);
      final c = from.chapterOf(from.chapters[0])..pages = 10;
      app.history
        ..record(c, 9)
        ..record(c, 3);
      await migrate(from, to, history: app.history, shelf: app.shelf, settings: app.settings);
      final e = (await app.history.everything())['b:t#c1.0']!;
      expect((e.page, e.marked), (3, false));
      expect(History.isFinished(e, 10), isTrue);
    });

    test('progress read later on the new source wins; settings the new one has stay', () async {
      final from = series('a', 'T', numbers: upTo(2)), to = series('b', 'T', numbers: upTo(2));
      app.shelf.add(from);
      app.history.record(from.chapterOf(from.chapters[0]), 3);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      app.history.record(to.chapterOf(to.chapters[0]), 7);
      app.settings
        ..setSeriesMode(from.seriesKey, 'rtl')
        ..setSeriesMode(to.seriesKey, 'webtoon');
      final m = await migrate(from, to, history: app.history, shelf: app.shelf, settings: app.settings);
      expect((await app.history.everything())['b:t#c1.0']!.page, 7);
      expect(app.settings.seriesMode(to.seriesKey), 'webtoon');
      m.undo();
      expect((await app.history.everything())['b:t#c1.0']!.page, 7);
      expect(app.settings.seriesMode(to.seriesKey), 'webtoon');
    });
  });

  testWidgets('Compare sources from a series page: Move here asks, moves, and the page becomes the new copy', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final a = series('a', 'Solo Leveling', numbers: upTo(80)), b = series('b', 'Solo Leveling', numbers: upTo(120));
    app.sources['a'] = SeriesSource('a', 'Alpha', [a]);
    app.sources['b'] = SeriesSource('b', 'Beta', [b]);
    app.shelf.add(a);
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const SizedBox()));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(a)));
    await t.pumpAndSettle();
    openVersions(t.element(find.byType(DetailScreen)), a);
    await t.pumpAndSettle();
    expect(find.text('Compare sources'), findsOneWidget);
    expect(find.text('Current'), findsOneWidget);
    expect(t.getTopLeft(find.textContaining('Beta · 120', findRichText: true)).dy,
        lessThan(t.getTopLeft(find.textContaining('Alpha · 80', findRichText: true)).dy), reason: 'best first');
    await t.tap(find.text('Move here'));
    await t.pumpAndSettle();
    expect(find.text('Move to Beta?'), findsOneWidget);
    await t.tap(find.text('Move'));
    await t.pumpAndSettle();
    expect(app.shelf.entries.keys, ['b:solo-leveling']);
    expect(find.byType(VersionsScreen), findsNothing);
    expect(t.widget<DetailScreen>(find.byType(DetailScreen)).gallery.source, 'b');
    expect(find.text('Moved to Beta'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Better sources goes through the picked titles and moves one on request', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('versions.quality', false);
    final a = series('a', 'Solo Leveling', numbers: upTo(80)), lone = series('a', 'Only here', numbers: upTo(3)), best = series('a', 'Best here', numbers: upTo(9));
    app.sources['a'] = SeriesSource('a', 'Alpha', [a, lone, best]);
    app.sources['b'] = SeriesSource('b', 'Beta', [series('b', 'Solo Leveling', numbers: upTo(120)), series('b', 'Best here', numbers: upTo(4))]);
    app.shelf.addAll([a, lone, best]);
    await t.pumpWidget(MaterialApp(home: BetterSourcesScreen([a, lone, best])));
    await t.pumpAndSettle();
    expect(find.text('3 of 3 checked'), findsOneWidget);
    expect(find.text('No other source has it'), findsOneWidget);
    expect(find.text('Already the best copy'), findsOneWidget);
    expect(find.textContaining('Beta · 120 chapters', findRichText: true), findsOneWidget);
    await t.tap(find.text('Move'));
    await t.pumpAndSettle();
    await t.tap(find.text('Move').last);
    await t.pumpAndSettle();
    expect(find.textContaining('Beta · Moved here', findRichText: true), findsOneWidget);
    expect(app.shelf.entries.keys.toSet(), {'b:solo-leveling', 'a:only-here', 'a:best-here'});
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
