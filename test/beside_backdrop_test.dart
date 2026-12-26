import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/widgets.dart' show CoverImage, NoCover;
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

/// A white picture that arrives when [come] does.
class _Late extends ImageProvider<_Late> {
  _Late(this.picture);
  final ui.Image picture;
  final come = Completer<void>();
  @override
  Future<_Late> obtainKey(ImageConfiguration c) => Future.value(this);
  @override
  ImageStreamCompleter loadImage(_Late key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(come.future.then((_) => ImageInfo(image: picture.clone())));
}

void main() {
  late Pick pick;
  late Map<String, _Late> covers;
  final page = GlobalKey();

  Future<void> show(WidgetTester t, List<String> titles) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.settings.set('theme.animations', true);
    final white = (await t.runAsync(() {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(Colors.white, BlendMode.src);
      return r.endRecording().toImage(8, 8);
    }))!;
    addTearDown(white.dispose);
    covers = {for (final k in titles) k: _Late(white)};
    pick = Pick();
    addTearDown(pick.dispose);
    addTearDown(() => t.pumpWidget(const SizedBox()));
    pick.show(titles.first);
    await t.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: RepaintBoundary(
            key: page,
            child: Beside(
                follow: pick,
                shown: (_) {
                  final key = pick.key!, cover = covers[key];
                  return Picked(
                      key: key,
                      cover: (_) => cover == null ? const NoCover() : CoverImage(cover, key: ValueKey(key), fit: BoxFit.cover),
                      panel: const SizedBox());
                },
                child: const SizedBox.expand()))));
  }

  /// How bright the background is, over the middle of the page's top.
  Future<int> light(WidgetTester t) async => (await t.runAsync(() async {
        final image = await (page.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final at = data.getUint8((100 * image.width + 500) * 4);
        image.dispose();
        return at;
      }))!;

  Future<void> arrive(WidgetTester t, String key) async {
    covers[key]!.come.complete();
    await t.pump();
    await t.pump();
    await t.pump();
  }

  testWidgets('the cover behind the page stays until the next one is here, and never darkens between them', (t) async {
    await show(t, ['a', 'b']);
    await arrive(t, 'a');
    await t.pumpAndSettle();
    final full = await light(t);
    expect(full, greaterThan(80), reason: 'a white cover lights the page');

    pick.show('b');
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(await light(t), full, reason: 'before its cover is here');

    await arrive(t, 'b');
    for (var ms = 0; ms <= 350; ms += 50) {
      expect(await light(t), closeTo(full, 2), reason: '$ms ms into the change');
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(CoverImage, skipOffstage: false), findsOneWidget, reason: 'the one before is gone');
  });

  testWidgets('picking on before a cover is here skips it, and a title without one still takes its place', (t) async {
    await show(t, ['a', 'b', 'c']);
    await arrive(t, 'a');
    await t.pumpAndSettle();
    pick.show('b');
    await t.pump();
    pick.show('c');
    await t.pump();
    expect(find.byKey(const ValueKey('b')), findsNothing);
    await arrive(t, 'c');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('c')), findsOneWidget);
    expect(find.byKey(const ValueKey('a')), findsNothing);
    pick.show('none');
    await t.pumpAndSettle();
    expect(find.byType(NoCover), findsOneWidget);
    expect(find.byType(CoverImage), findsNothing);
  });

  testWidgets('going back while the next cover is on its way keeps the one shown', (t) async {
    await show(t, ['a', 'b']);
    await arrive(t, 'a');
    await t.pumpAndSettle();
    pick.show('b');
    await t.pump();
    pick.show('a');
    await t.pump();
    expect(find.byKey(const ValueKey('a')), findsOneWidget);
    expect(find.byKey(const ValueKey('b')), findsNothing);
  });
}
