import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/title_page.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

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

  final shot = GlobalKey();

  /// How bright each row of the window is, at its brightest between [from] and [to].
  Future<List<int>> rows(WidgetTester t, int from, int to) async {
    final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = (await t.runAsync(box.toImage))!, data = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
    return [for (var y = 0; y < image.height; y++) [for (var x = from; x < to; x++) data.getUint8((y * image.width + x) * 4 + 1)].reduce(math.max)];
  }

  Widget dark(Widget page) => RepaintBoundary(
      key: shot, child: MaterialApp(debugShowCheckedModeBanner: false, theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue, brightness: Brightness.dark)), home: Scaffold(body: page)));

  /// Going down, a fade never gets lighter again.
  void fades(List<int> rows, int from, int to, String reason) {
    for (var y = from; y < to; y++) {
      expect(rows[y + 1], lessThanOrEqualTo(rows[y] + 3), reason: '$reason, at $y');
    }
  }

  for (final (name, size) in [('sharp on a phone', const Size(390, 844)), ('blurred on a wider page', const Size(800, 900))]) {
    testWidgets('the cover behind a title never shows past its fade, wherever it scrolled to: $name', (t) async {
      await start(t, layout: 'touch', size: size, style: 'material');
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await t.pumpWidget(dark(TitlePage(
        title: '',
        cover: (_, _, _, {blurred = false}) => const ColoredBox(color: Colors.white),
        controller: scroll,
        tabs: [TitleTab('About', (_) => const [SliverToBoxAdapter(child: SizedBox(height: 3000))])],
      )));
      for (final at in [0.0, 20.0, 20.5, 21.0, 21.5]) {
        scroll.jumpTo(at);
        await t.pump();
        fades(await rows(t, 0, 10), 200, 700, 'scrolled $at');
      }
    });
  }

  testWidgets('nor does the one behind a list and its picked title, on a window of any height', (t) async {
    await start(t, layout: 'desktop', size: const Size(1200, 700));
    final pick = Pick();
    addTearDown(pick.dispose);
    for (final part in [0.0, .3, .5, .8]) {
      await t.pumpWidget(dark(Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          height: 400 + part,
          child: Beside(
            follow: pick,
            shown: (_) => Picked(
                key: 'a',
                cover: (_) => Builder(builder: (context) {
                      WidgetsBinding.instance.addPostFrameCallback((_) => context.mounted ? const CoverSettled().dispatch(context) : null);
                      return const ColoredBox(color: Colors.white, child: SizedBox.expand());
                    }),
                panel: const SizedBox()),
            child: const SizedBox(),
          ),
        ),
      )));
      await t.pumpAndSettle();
      final r = await rows(t, 100, 110);
      expect(r[100], greaterThan(60), reason: 'the cover shows');
      fades(r, 200, 420, 'ending at $part of a pixel');
    }
  });

  testWidgets('a search over a clear bar leaves what is behind the page as it was, and hides the bar', (t) async {
    await start(t, layout: 'desktop', size: const Size(1000, 600));
    final text = TextEditingController(), focus = FocusNode();
    addTearDown(text.dispose);
    addTearDown(focus.dispose);
    Widget page({required bool searching}) => dark(ColoredBox(
        color: const Color(0xFF00C000),
        child: Pane(
          clear: true,
          title: 'MMMMMM',
          search: searching ? BarSearch('', controller: text, focus: focus, onChanged: (_) {}, onClosed: () {}) : null,
          body: const SizedBox(),
        )));
    Future<Set<int>> colours() async {
      final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = (await t.runAsync(box.toImage))!, data = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      // Under the bar's top, above the field, and beside it.
      return {
        for (var y = 0; y < 4; y++) for (var x = 0; x < image.width; x++) data.getUint32((y * image.width + x) * 4),
        for (var y = 0; y < 60; y++) for (var x = 0; x < 12; x++) data.getUint32((y * image.width + x) * 4),
      };
    }

    await t.pumpWidget(page(searching: false));
    expect(await colours(), {0x00C000FF});
    final title = t.getRect(find.text('MMMMMM'));
    await t.pumpWidget(page(searching: true));
    await t.pumpAndSettle();
    expect(await colours(), {0x00C000FF});
    final clip = t.renderObject<RenderClipPath>(find.ancestor(of: find.text('MMMMMM'), matching: find.byType(ClipPath)).first);
    expect(clip.clipper!.getClip(clip.size).contains(clip.globalToLocal(title.center)), isFalse, reason: 'the title is under the field');
  });
}
