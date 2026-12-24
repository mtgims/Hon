import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/reader_screen.dart';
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
          : (
              label: 'Chapter 0',
              load: () async {
                loaded++;
                return (gallery: second, pages: files);
              },
            );
      app.settings.pickMode(first, mode, tall: true);
      await t.pumpWidget(MaterialApp(home: ReaderScreen(first, pages: files, chapters: neighbours)));
      await load(t);
      var sawGap = false;
      for (var i = 0; i < 30 && app.history.of(second) == null; i++) {
        if (mode == 'webtoon') {
          await t.drag(find.byType(ListView), const Offset(0, -600));
        } else {
          await t.drag(find.byType(PageView), const Offset(-300, 0));
        }
        await load(t);
        sawGap |= find.text('Finished: Chapter -1').evaluate().isNotEmpty;
      }
      expect(loaded, 1);
      expect(sawGap, isTrue, reason: 'a gap between the chapters says which ended and which begins');
      expect(find.text('Next: Chapter 0'), findsWidgets);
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
          d > 0 || g.key == first.key ? null : (label: 'Chapter -1', load: () async => (gallery: first, pages: files));
      app.settings.pickMode(second, mode, tall: true);
      await t.pumpWidget(MaterialApp(home: ReaderScreen(second, pages: files, chapters: neighbours)));
      await load(t);
      expect(find.text('Finished: Chapter -1'), findsNothing);
      for (var i = 0; i < 3 && find.text('Finished: Chapter -1').evaluate().isEmpty; i++) {
        if (mode == 'webtoon') {
          await t.drag(find.byType(ListView), const Offset(0, 600));
        } else {
          await t.drag(find.byType(PageView), const Offset(300, 0));
        }
        await load(t);
      }
      expect(find.text('Finished: Chapter -1'), findsOneWidget, reason: 'the gap between, where the reader was');
      expect(find.text('Next: Chapter 0'), findsOneWidget);
      if (mode == 'webtoon') {
        await t.drag(find.byType(ListView), const Offset(0, 300));
      } else {
        await t.drag(find.byType(PageView), const Offset(300, 0));
      }
      await load(t);
      expect(app.history.of(first)?.page, 4, reason: 'on the last page of the chapter before');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
