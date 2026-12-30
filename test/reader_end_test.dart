import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/reader_glow.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;

// BaeToon's Pick Me Up, chapters -1 and 0 from manganato and mangabuddy: a notice and a tall page,
// then two banners a few hundred pixels high, so the middle of the screen never reached them.
final series = Gallery(source: 'none', id: 's', title: 'S', kind: 'series', tags: [Tag('type', 'webtoon')],
    chapters: [Chapter(id: 'c1', title: '', number: -1, pages: 5), Chapter(id: 'c2', title: '', number: 0, pages: 5)]);
final first = series.chapterOf(series.chapters[0]), second = series.chapterOf(series.chapters[1]);

Future<List<FilePage>> pages(WidgetTester t) async {
  late List<FilePage> out;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.deleteSync(recursive: true));
    FilePage page(String name, int w, int h) =>
        FilePage(File('${d.path}/$name.png')..writeAsBytesSync(img.encodePng(img.Image(width: w, height: h))));
    out = [page('notice', 720, 900), page('tall', 720, 3000), page('art', 720, 1800), page('banner', 720, 259), page('banner2', 720, 259)];
  });
  return out;
}

Future<void> load(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
}

/// Pumps until [test] holds, however long the files take to read; what's expected is checked after it.
Future<void> until(WidgetTester t, bool Function() test) async {
  for (var i = 0; i < 500 && !test(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

/// How strongly [text] shows.
double shownAt(WidgetTester t, String text) =>
    t.widget<FadeTransition>(find.ancestor(of: find.text(text), matching: find.byType(FadeTransition)).first).opacity.value;

void main() {
  testWidgets('in continuous scroll, scrolled to the end of a chapter whose last pages are short, it is at its last page', (t) async {
    await start(t);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(first, pages: await pages(t))));
    await load(t);
    for (var i = 0; i < 15; i++) {
      await t.drag(find.byType(ListView), const Offset(0, -600));
      await load(t);
    }
    final strip = t.widget<ListView>(find.byType(ListView)).controller!;
    expect(strip.offset, strip.position.maxScrollExtent, reason: 'scrolled as far as it goes');
    expect(app.history.finished(first), isTrue, reason: 'read to its last page');
    await t.tapAt(const Offset(187, 417));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('5'), findsWidgets, reason: 'the slider says the last page');
    await t.pumpWidget(const SizedBox());
  });

  for (final mode in ['webtoon', 'ltr']) {
    testWidgets('reading runs on from one chapter into the next ($mode)', (t) async {
      await start(t);
      final files = await pages(t);
      var loaded = 0;
      Future<Neighbour?> neighbours(Gallery g, int d) async => d < 0 || g.key == second.key
          ? null
          : Neighbour(
              label: 'Chapter 0',
              load: () async {
                loaded++;
                return (gallery: second, pages: files);
              },
            );
      app.settings.pickMode(first, mode, tall: true);
      await t.pumpWidget(MaterialApp(home: ReaderScreen(first, pages: files, chapters: neighbours)));
      await load(t);
      var named = false;
      for (var i = 0; i < 30 && app.history.of(second) == null; i++) {
        if (mode == 'webtoon') {
          await t.drag(find.byType(ListView), const Offset(0, -600));
        } else {
          await t.drag(find.byType(PageView), const Offset(-300, 0));
        }
        await load(t);
        named |= mode == 'webtoon' ? find.text('Finished: Chapter -1').evaluate().isNotEmpty : find.text('Chapter 0').evaluate().isNotEmpty;
      }
      expect(loaded, 1);
      expect(named, isTrue, reason: 'the next chapter says its name');
      if (mode == 'ltr') {
        expect(app.history.of(second)!.page, 0);
        await t.pump(const Duration(seconds: 3));
        await t.pump();
        expect(shownAt(t, 'Chapter 0'), 0, reason: 'and it goes by itself');
      }
      expect(app.history.finished(first), isTrue, reason: 'read on past its end');
      expect(app.history.of(second), isNotNull, reason: 'reading the next chapter, in the same reader');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['webtoon', 'ltr']) {
    testWidgets('going back past the first page brings the chapter before, and the view stays put ($mode)', (t) async {
      await start(t);
      final files = await pages(t);
      Future<Neighbour?> neighbours(Gallery g, int d) async =>
          d > 0 || g.key == first.key ? null : Neighbour(label: 'Chapter -1', load: () async => (gallery: first, pages: files));
      app.settings.pickMode(second, mode, tall: true);
      await t.pumpWidget(MaterialApp(home: ReaderScreen(second, pages: files, chapters: neighbours)));
      await load(t);
      final list = mode == 'webtoon' ? find.byType(ListView) : find.byType(PageView);
      final back = mode == 'webtoon' ? const Offset(0, 300) : const Offset(300, 0);
      expect(find.text('Finished: Chapter -1'), findsNothing);
      var between = false;
      for (var i = 0; i < 6 && app.history.of(first) == null; i++) {
        await t.drag(list, back);
        await load(t);
        between |= find.text('Finished: Chapter -1').evaluate().isNotEmpty;
      }
      expect(between, mode == 'webtoon', reason: 'a gap between the chapters on the strip only');
      expect(app.history.of(first)?.page, 4, reason: 'on the last page of the chapter before');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the light between chapters goes with its setting, and turning on ends the name', (t) async {
    await start(t);
    final files = await pages(t);
    app.settings.pickMode(first, 'ltr', tall: true);
    await t.pumpWidget(MaterialApp(
        home: ReaderScreen(first, pages: files, start: 4, chapters: (g, d) async => d < 0 || g.key == second.key ? null : Neighbour(label: 'Chapter 0', load: () async => (gallery: second, pages: files)))));
    await load(t);
    final glow = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is GlowBehind);
    expect(glow, findsNothing);
    await t.drag(find.byType(PageView), const Offset(-300, 0));
    await load(t);
    expect(glow, findsOneWidget);
    expect(shownAt(t, 'Chapter 0'), 1);
    app.settings.set('reader.glow', false);
    await t.pump();
    expect(glow, findsNothing);
    expect(shownAt(t, 'Chapter 0'), 1, reason: 'the name stays');
    await t.drag(find.byType(PageView), const Offset(-300, 0));
    await until(t, () => shownAt(t, 'Chapter 0') == 0);
    expect(shownAt(t, 'Chapter 0'), 0);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final mode in ['webtoon', 'ltr']) {
    testWidgets("the light into the next chapter is asked for before the chapter's end shows ($mode)", (t) async {
      await start(t);
      final files = await pages(t);
      // Sizes known, as for a chapter opened before: the end is never near the screen meanwhile.
      for (final (i, h) in [900, 3000, 1800, 259, 259].indexed) {
        fileSizes[pageImage(files[i])] = Size(720, h.toDouble());
      }
      app.settings.pickMode(first, mode, tall: true);
      await t.pumpWidget(MaterialApp(
          home: ReaderScreen(first, pages: files, start: 2, chapters: (g, d) async => d < 0 || g.key == second.key ? null : Neighbour(label: 'Chapter 0', load: () async => (gallery: second, pages: files)))));
      await load(t);
      // A light's small copies of the pages are the only pictures decoded this narrow.
      final narrow = BoxImage(FileImage(files.first.file), width: 48, height: 1 << 20, fit: BoxFit.contain, page: true);
      expect(await t.runAsync(() async => (await narrow.obtainCacheStatus(configuration: ImageConfiguration.empty))!.untracked), isFalse);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('closed while the light is still worked out, the reader goes without an error', (t) async {
    await start(t);
    final files = await pages(t);
    final chapter = ReadChapter((gallery: first, pages: files));
    for (var steps = 0; steps < 14; steps++) {
      final vsync = _Vsync();
      final glows = Glows(vsync, page: (c, i) => FileImage(files[i].file), tone: (_) => (light: false, tint: null));
      expect(glows.between(chapter, chapter), isNull);
      // Each step lets one wait of its work end; what follows it runs at the pump.
      for (var i = 0; i < steps; i++) {
        if (i > 0) await t.pump();
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      }
      glows.dispose();
      vsync.gone = true;
      await load(t);
      expect(t.takeException(), isNull, reason: 'closed after $steps steps');
    }
  });
}

/// As a closed screen: it gives no tickers any more.
class _Vsync implements TickerProvider {
  bool gone = false;
  @override
  Ticker createTicker(TickerCallback onTick) => gone ? throw StateError('unmounted') : Ticker(onTick);
}
