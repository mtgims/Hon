import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_end_test.dart' show load;
import 'reader_resume_test.dart' show chapter, close, saved;
import 'reading_mode_test.dart' show start;

/// Pumps the chapter in, frame by frame: how many frames drew a page, each in its own shape.
Future<int> frames(WidgetTester t, LibraryItem item, {double? width}) async {
  final reader = (await t.runAsync(() => readerFor(chapter, item: item)))!;
  await t.pumpWidget(MaterialApp(home: reader));
  var drawn = 0;
  for (var frame = 0; frame < 30; frame++) {
    for (final e in find.byType(RawImage).evaluate()) {
      final image = (e.widget as RawImage).image;
      if (image == null) continue;
      drawn++;
      final box = (e.renderObject! as RenderBox).size;
      expect(box.height / box.width, moreOrLessEquals(image.height / image.width, epsilon: .05), reason: 'frame $frame');
      if (width != null) expect(box.width, width, reason: 'frame $frame');
    }
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 16));
  }
  return drawn;
}

void main() {
  testWidgets('a long page is never drawn squeezed: not as it loads, nor when its chapter opens again', (t) async {
    await start(t);
    final item = await saved(t);
    expect(await frames(t, item), isPositive);
    await load(t);
    await close(t);
    expect(await frames(t, item), isPositive);
    await close(t);
  });

  testWidgets('with pages fitted to the width, a long page is never drawn smaller first', (t) async {
    await start(t);
    app.settings
      ..set('reader.modeStrip', 'ltr')
      ..set('reader.fit', 'width');
    final item = await saved(t);
    expect(await frames(t, item, width: 375), isPositive);
    await load(t);
    await close(t);
    expect(await frames(t, item, width: 375), isPositive);
    await close(t);
  });

  // Android's page transition shows a picture of the reader's first frame until it ends.
  testWidgets("a chapter opened again is at the reader's place from its first frame", (t) async {
    await start(t);
    final item = await saved(t);
    Future<void> open() async {
      final reader = (await t.runAsync(() => readerFor(chapter, item: item)))!;
      await t.pumpWidget(MaterialApp(home: reader));
    }

    Rect page() => t.getRect(find.byType(RawImage).first);
    await open();
    await load(t);
    for (var i = 0; i < 6; i++) {
      await t.drag(find.byType(ListView), const Offset(0, -700));
      await load(t);
    }
    final left = page();
    expect(left.top, lessThan(-834), reason: 'screens down a page');
    await close(t);
    await open();
    expect(page().height, left.height);
    expect(page().top, moreOrLessEquals(left.top, epsilon: 1));
    await close(t);
  });

  testWidgets('what was on screen when the reader closed is there in its first frame again, however little the image cache keeps', (t) async {
    await start(t);
    final cache = PaintingBinding.instance.imageCache, room = cache.maximumSizeBytes;
    addTearDown(() => cache.maximumSizeBytes = room);
    cache.maximumSizeBytes = 1;
    final item = await saved(t);
    Future<void> open() async {
      final reader = (await t.runAsync(() => readerFor(chapter, item: item)))!;
      await t.pumpWidget(MaterialApp(home: reader));
    }

    int drawn() => find.byType(RawImage).evaluate().where((e) => (e.widget as RawImage).image != null).length;
    await open();
    expect(drawn(), 0);
    await load(t);
    await close(t);
    expect(cache.liveImageCount, 1, reason: 'page 1 fills the screen: the pages loaded ahead go');
    await open();
    expect(drawn(), 1);
    await load(t);
    await close(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    expect(cache.liveImageCount, 0, reason: 'nothing is kept in the background');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
}
