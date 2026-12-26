import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a bright cover never shows past the fade at the foot of its card, wherever on a pixel the card ends', (t) async {
    for (final part in [0.0, .25, .5, .75]) {
      final key = GlobalKey();
      await t.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: RepaintBoundary(
          key: key,
          child: Container(
            color: Colors.black,
            width: 100,
            height: 160,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 100,
              height: 140 + part,
              child: const Material(
                color: Colors.black,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10))),
                child: TitledCover(cover: ColoredBox(color: Colors.white), title: SizedBox(height: 30)),
              ),
            ),
          ),
        )),
      ));
      final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = (await t.runAsync(() async => (await box.toImage()).toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      int at(int x, int y) => data.getUint8((y * 100 + x) * 4);
      expect(at(50, 40), 255, reason: 'the cover itself');
      // The fade ends at a tenth of the cover: 26 of 255.
      final foot = [for (var y = 138; y < 143; y++) for (var x = 12; x < 88; x++) at(x, y)].reduce(math.max);
      expect(foot, lessThan(40), reason: 'ending at $part of a pixel');
    }
  });

  testWidgets('covers in a grid have every edge on a whole pixel, and fill the row', (t) async {
    t.view.physicalSize = const Size(1501, 1200);
    addTearDown(t.view.reset);
    for (final (ratio, dir) in [(1.0, TextDirection.ltr), (1.5, TextDirection.ltr), (1.0, TextDirection.rtl)]) {
      t.view.devicePixelRatio = ratio;
      await t.pumpWidget(Directionality(
        textDirection: dir,
        child: Builder(
          builder: (context) => CustomScrollView(slivers: [
            SliverGrid.builder(
              gridDelegate: CoverGridDelegate.of(context, columns: 6, gap: 12, height: 271.43, count: 12),
              itemCount: 12,
              itemBuilder: (_, i) => SizedBox(key: ValueKey(i)),
            ),
          ]),
        ),
      ));
      final rects = [for (var i = 0; i < 12; i++) t.getRect(find.byKey(ValueKey(i)))];
      for (final r in rects) {
        for (final edge in [r.left, r.top, r.right, r.bottom]) {
          expect(edge * ratio, closeTo((edge * ratio).roundToDouble(), 1e-6), reason: '$r at $ratio');
        }
      }
      expect(rects.map((r) => r.left).reduce(math.min), 0);
      expect(rects.map((r) => r.right).reduce(math.max) * ratio, closeTo(1501, 1e-6));
    }
  });
}
