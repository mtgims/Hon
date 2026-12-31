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
import 'support/copies.dart';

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
        ..setSeriesChoices(SeriesChoice.mode, {from.seriesKey: 'rtl'})
        ..setSeriesChoices(SeriesChoice.fit, {from.seriesKey: 'width'})
        ..setSeriesChoices(SeriesChoice.pages, {from.seriesKey: 'always'})
        ..setSeriesChoices(SeriesChoice.cover, {from.seriesKey: 'paired'})
        ..setSeriesChoices(SeriesChoice.trim, {from.seriesKey: 'on'})
        ..setSeriesChoices(SeriesChoice.tone, {from.seriesKey: 'gray'})
        ..setSeriesChoices(SeriesChoice.download, {from.seriesKey: 'never'});
      List<String?> reads(Gallery s) => [for (final c in SeriesChoice.values) app.settings.seriesChoice(c, s.seriesKey)];

      final m = await migrate([(from: from, to: to, filesKept: false, language: '')], history: app.history, shelf: app.shelf, settings: app.settings);
      expect((m.readings.single.moved, m.readings.single.unmatched), (2, 1));
      expect(app.shelf.entries.keys, [to.seriesKey]);
      expect(app.shelf[to.seriesKey]!.categories, [cat.id]);
      expect(app.shelf[to.seriesKey]!.added, added);
      final h = (await app.history.everything());
      final done = h['b:solo-leveling#c1.0']!;
      expect((History.isFinished(done, 0), done.shown), (true, true), reason: 'read to the end there: read here, and still the last time it was');
      expect((h['b:solo-leveling#c2.0']!.page, h['b:solo-leveling#c2.0']!.marked), (4, false));
      expect(h['a:solo-leveling#c1.0'], isNotNull, reason: 'the old progress stays');
      expect([for (final e in app.history.latest) e.seriesKey], [to.seriesKey], reason: 'History lists the copy in the library, not both');
      expect(app.settings.chapterFilterFor(to.seriesKey).languages, {'en'});
      expect(reads(to), ['rtl', 'width', 'always', 'paired', 'on', 'gray', 'never']);

      await m.undo();
      expect(app.shelf.entries.keys, [from.seriesKey]);
      expect(app.shelf[from.seriesKey]!.categories, [cat.id]);
      expect((await app.history.everything()).keys.where((k) => k.startsWith('b:')), isEmpty);
      expect([for (final e in app.history.latest) e.seriesKey], [from.seriesKey]);
      expect(app.settings.hasChapterFilter(to.seriesKey), isFalse);
      expect(reads(to), everyElement(isNull));
      expect(reads(from), ['rtl', 'width', 'always', 'paired', 'on', 'gray', 'never']);
    });

    test('a chapter read before and being read again moves as read, still on History\'s list', () async {
      final from = series('a', 'T', numbers: upTo(2)), to = series('b', 'T', numbers: upTo(2));
      app.shelf.add(from);
      final c = from.chapterOf(from.chapters[0])..pages = 10;
      app.history
        ..record(c, 9)
        ..record(c, 3);
      await migrate([(from: from, to: to, filesKept: false, language: '')], history: app.history, shelf: app.shelf, settings: app.settings);
      final e = (await app.history.everything())['b:t#c1.0']!;
      expect((e.page, e.marked), (3, false));
      expect(History.isFinished(e, 10), isTrue);
    });

    test('only the language it was read in shows on a source with several, and progress goes to its chapters', () async {
      final from = series('a', 'T', numbers: upTo(3));
      final to = Gallery(source: 'b', id: 't', title: 'T', kind: 'series', chapters: [
        for (final l in ['fr', 'en', 'es']) for (final n in [1.0, 2.0, 3.0, 4.0]) Chapter(id: '$l$n', title: '', number: n, language: l),
      ]);
      app.shelf.add(from);
      app.history.record(from.chapterOf(from.chapters[0])..pages = 10, 9);
      final m = await migrate([(from: from, to: to, filesKept: false, language: 'en')], history: app.history, shelf: app.shelf, settings: app.settings);
      expect(app.settings.chapterFilterFor('b:t').languages, {'en'});
      expect([for (final k in (await app.history.everything()).keys) if (k.startsWith('b:')) k], ['b:t#en1.0']);
      await m.undo();
      expect(app.settings.hasChapterFilter('b:t'), isFalse);
    });

    test("chapters only the new source has aren't new to someone who read past them, until Undo", () async {
      final from = series('a', 'T', numbers: upTo(5)), to = series('b', 'T', numbers: [0, 1, 2, 2.5, 3, 4, 4.5, 5, 6]);
      app.shelf.add(from);
      for (final c in from.chapters.take(3)) {
        app.history.record(from.chapterOf(c)..pages = 10, 9);
      }
      final m = await migrate([(from: from, to: to, filesKept: false, language: '')], history: app.history, shelf: app.shelf, settings: app.settings);
      expect({for (final MapEntry(:key, :value) in (await app.history.everything()).entries) if (key.startsWith('b:')) value.number: value.marked},
          {0.0: true, 1.0: false, 2.0: false, 2.5: true, 3.0: false}, reason: 'read up to 3: 4, 4.5 and what follows are still to read');
      expect(m.readings.single.moved, 3);
      await m.undo();
      expect((await app.history.everything()).keys.where((k) => k.startsWith('b:')), isEmpty);
    });

    test('progress read later on the new source wins; settings the new one has stay', () async {
      final from = series('a', 'T', numbers: upTo(2)), to = series('b', 'T', numbers: upTo(2));
      app.shelf.add(from);
      app.history.record(from.chapterOf(from.chapters[0]), 3);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      app.history.record(to.chapterOf(to.chapters[0]), 7);
      app.settings
        ..setSeriesChoices(SeriesChoice.mode, {from.seriesKey: 'rtl'})
        ..setSeriesChoices(SeriesChoice.mode, {to.seriesKey: 'webtoon'});
      final m = await migrate([(from: from, to: to, filesKept: false, language: '')], history: app.history, shelf: app.shelf, settings: app.settings);
      expect((await app.history.everything())['b:t#c1.0']!.page, 7);
      expect(app.settings.seriesChoice(SeriesChoice.mode, to.seriesKey), 'webtoon');
      await m.undo();
      expect((await app.history.everything())['b:t#c1.0']!.page, 7);
      expect(app.settings.seriesChoice(SeriesChoice.mode, to.seriesKey), 'webtoon');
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
    expect(t.getTopLeft(copyOf('Beta', '120 chapters')).dy,
        lessThan(t.getTopLeft(copyOf('Alpha', '80 chapters')).dy), reason: 'best first');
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
}
