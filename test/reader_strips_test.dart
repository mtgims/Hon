import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/reader_session.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

// Manga Ball's "Mato Seihei no Slave" chapter 0 (Articuno, from ComicK): every page cut into
// 1133×1500 and a 1133×100 strip, so "One page" showed a sliver every other page.
void main() {
  test('a page as wide as the one before and under a third of its height is a strip', () {
    const page = Size(1133, 1500), strip = Size(1133, 100);
    expect(stripsOf({0: page, 1: strip, 2: page, 3: strip}, 4), {1, 3});
    expect(stripsOf({0: page, 1: strip, 2: strip}, 3), {1, 2}, reason: 'several strips under one page');
    expect(stripsOf({0: page, 1: const Size(1000, 100)}, 2), isEmpty, reason: 'another width');
    // MangaDot's "I Got Reincarnated as a Mid-Boss…": the cover as 1350×1500 and its title, 1350×420.
    expect(stripsOf({0: const Size(1350, 1500), 1: const Size(1350, 420)}, 2), {1});
    expect(stripsOf({0: page, 1: const Size(1133, 520)}, 2), isEmpty, reason: 'more than a third');
    expect(stripsOf({1: strip}, 2), isEmpty, reason: 'the page before is not known yet');
    expect(stripsOf({0: strip, 1: strip}, 2), isEmpty, reason: 'a short first page is a page');
  });

  test('spreads take a page with its strips as one, also two side by side', () {
    expect(buildSpreads(4, two: false, coverAlone: false, strips: {1, 3}), [[0, 1], [2, 3]]);
    expect(buildSpreads(5, two: true, coverAlone: true, strips: {2, 4}), [[0], [1, 2, 3, 4]]);
    expect(buildSpreads(3, two: false, coverAlone: false), [[0], [1], [2]]);
  });

  test('a drawing across two pages stands alone, and the pairs start again after it', () {
    expect(buildSpreads(8, two: true, coverAlone: true, wide: {4}), [[0], [1, 2], [3], [4], [5, 6], [7]]);
    expect(buildSpreads(5, two: true, coverAlone: true, wide: {1, 2}), [[0], [1], [2], [3, 4]]);
    expect(buildSpreads(4, two: true, coverAlone: false, wide: {0}), [[0], [1, 2], [3]]);
    final s = ReaderSession(seriesKey: 'w', count: 6)..layOut(two: true, coverAlone: true, joinStrips: true);
    s.measured(2, const Size(2200, 1500));
    expect(s.layOut(two: true, coverAlone: true, joinStrips: true), isTrue);
    expect(s.spreads, [[0], [1], [2], [3, 4], [5]]);
    s.layOut(two: false, coverAlone: true, joinStrips: true);
    expect(s.spreads, [[0], [1], [2], [3], [4], [5]]);
  });

  test('the pairs move by one, from a drawing across two pages up to the next', () {
    expect(buildSpreads(9, two: true, coverAlone: true, wide: {3}, shifted: {4}), [[0], [1, 2], [3], [4], [5, 6], [7, 8]]);
    expect(buildSpreads(6, two: true, coverAlone: true, wide: {0}, shifted: {1}), [[0], [1], [2, 3], [4, 5]]);
    final s = ReaderSession(seriesKey: 's', count: 10);
    s
      ..measured(3, const Size(2200, 1500))
      ..measured(8, const Size(2200, 1500));
    bool lay() => s.layOut(two: true, coverAlone: true, joinStrips: true);
    lay();
    expect(s.spreads, [[0], [1, 2], [3], [4, 5], [6, 7], [8], [9]]);
    s.page = 6;
    expect(s.shift(joinStrips: true), isTrue);
    expect(lay(), isTrue);
    expect(s.spreads, [[0], [1, 2], [3], [4], [5, 6], [7], [8], [9]]);
    expect(s.spreads[s.spreadOf(6)], [5, 6]);
    s
      ..shift(joinStrips: true)
      ..page = 2;
    lay();
    expect(s.spreads, [[0], [1, 2], [3], [4, 5], [6, 7], [8], [9]]);
    expect(s.shift(joinStrips: true), isFalse, reason: "from the chapter's start the first page's own choice says");
  });

  testWidgets("One page reads a cut-up chapter as whole pages; turned off, each image is a page", (t) async {
    late List<LocalPage> files;
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      files = [
        for (var i = 0; i < 4; i++)
          FilePage(await File('${d.path}/$i.png').writeAsBytes(img.encodePng(img.Image(width: 1133, height: i.isOdd ? 100 : 1500)))),
      ];
    });
    app.settings
      ..set('theme.motion', 'off')
      ..set('reader.pageNumber', true)
      ..set('reader.double', 'never');
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 4), pages: files)));
    Future<void> load() async {
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
    }

    await load();
    expect(find.text('1 / 4'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load();
    expect(find.text('3 / 4'), findsOneWidget, reason: 'the strip came with page 1');
    expect(find.byType(PagePicture), findsNWidgets(2), reason: 'page 3 and its strip, one under the other');

    app.settings.set('reader.joinStrips', false);
    await load();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load();
    expect(find.text('4 / 4'), findsOneWidget, reason: 'turned off, the strip is a page of its own');
    await t.pumpWidget(const SizedBox());
  });

  // Pages measured as they came into reach rebuilt the page view, so a swipe onto a page not
  // seen yet jumped there instead of sliding.
  testWidgets('strips found while reading keep the page view, so swipes slide', (t) async {
    late List<LocalPage> files;
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      files = [
        for (var i = 0; i < 12; i++)
          FilePage(await File('${d.path}/$i.png').writeAsBytes(img.encodePng(img.Image(width: 1133, height: i.isOdd ? 100 : 1500)))),
      ];
    });
    app.settings
      ..set('theme.motion', 'off')
      ..set('reader.pageNumber', true)
      ..set('reader.preload', 0)
      ..set('reader.double', 'never');
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 12), pages: files)));
    Future<void> load() async {
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
    }

    await load();
    final view = t.state(find.byType(PageView));
    for (final shown in ['3 / 12', '5 / 12', '7 / 12']) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await load();
      expect(find.text(shown), findsOneWidget);
      expect(t.state(find.byType(PageView)), same(view), reason: 'the same page view at $shown');
    }
  });
}
