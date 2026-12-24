import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'reader_end_test.dart' show load;
import 'reading_mode_test.dart' show start;

// A webtoon's pages are many screens high: 8 on this 375 px wide one.
final series = Gallery(source: 'none', id: 'w', title: 'W', kind: 'series', tags: [Tag('type', 'webtoon')],
    chapters: [Chapter(id: 'c1', title: '', number: 1, pages: 4)]);
final chapter = series.chapterOf(series.chapters.first);

Future<LibraryItem> saved(WidgetTester t) async {
  late LibraryItem out;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.deleteSync(recursive: true));
    for (var i = 1; i <= 4; i++) {
      File('${d.path}/$i.png').writeAsBytesSync(img.encodePng(img.Image(width: 90, height: i == 1 ? 300 : 1600)));
    }
    out = LibraryItem(chapter, d.path, DateTime(2026));
  });
  return out;
}

Future<ScrollController> open(WidgetTester t, LibraryItem item) async {
  final reader = (await t.runAsync(() => readerFor(chapter, item: item)))!;
  await t.pumpWidget(MaterialApp(home: reader));
  await load(t);
  return t.widget<ListView>(find.byType(ListView)).controller!;
}

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump();
}

void main() {
  testWidgets('a chapter left partway down a long page opens there again, not at the top of that page', (t) async {
    await start(t);
    final item = await saved(t);
    var strip = await open(t, item);
    for (var i = 0; i < 6; i++) {
      await t.drag(find.byType(ListView), const Offset(0, -700));
      await load(t);
    }
    final left = strip.offset;
    // Above page 2: the gap before the chapter (45% of the screen) and page 1, 1250 high.
    expect(left, greaterThan(375.3 + 1250 + 834 * 2), reason: 'screens down page 2');
    expect(app.history.of(chapter)?.page, 1);
    await close(t);

    strip = await open(t, item);
    expect(strip.offset, moreOrLessEquals(left, epsilon: 1));
    await close(t);
    strip = await open(t, item);
    expect(strip.offset, moreOrLessEquals(left, epsilon: 1), reason: 'opened and closed without scrolling');
    await close(t);
  });

  testWidgets('leaving at once after a scroll keeps the place, and a turned screen shows the same spot', (t) async {
    await start(t);
    final item = await saved(t);
    var strip = await open(t, item);
    for (var i = 0; i < 4; i++) {
      await t.drag(find.byType(ListView), const Offset(0, -700));
      await load(t);
    }
    await t.drag(find.byType(ListView), const Offset(0, -500));
    await t.pump();
    final left = strip.offset, within = (left + 834 / 2 - 375.3 - 1250) / (375 / 90 * 1600);
    await close(t);
    expect(app.history.of(chapter)?.within, moreOrLessEquals(within, epsilon: .001));

    strip = await open(t, item);
    t.view.physicalSize = const Size(834, 375);
    await load(t);
    // At 834 wide the gap is 220 high, page 1 2780 and page 2 14826.7.
    expect(strip.offset + 375 / 2, moreOrLessEquals(220 + 2780 + within * 834 / 90 * 1600, epsilon: 2));
    await close(t);
  });

  testWidgets('scrolling while the chapter loads is the reader’s: it is not pulled back', (t) async {
    await start(t);
    final item = await saved(t);
    app.history.record(chapter, 1, within: .5);
    final reader = (await t.runAsync(() => readerFor(chapter, item: item)))!;
    await t.pumpWidget(MaterialApp(home: reader));
    await t.pump();
    await t.pump();
    final strip = t.widget<ListView>(find.byType(ListView)).controller!;
    final before = strip.offset;
    await t.drag(find.byType(ListView), const Offset(0, 200));
    await t.pump();
    expect(strip.offset, lessThan(before));
    final now = strip.offset;
    await load(t);
    expect(app.history.of(chapter)?.page, isNotNull);
    expect(strip.offset, lessThan(now + 1250), reason: 'only made room for page 1’s real height');
    await close(t);
  });
}
