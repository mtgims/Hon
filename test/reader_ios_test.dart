// The reader's bars follow the iOS style: frosted (unless turned off), Apple's slider, centred
// title, tools as icons that still say what they are. Android keeps its own.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

Future<void> open(WidgetTester t, {required String style, bool frosted = true, TargetPlatform? device}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late List<FilePage> pages;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    pages = [];
    for (var i = 0; i < 3; i++) {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(Color(0xFF203040 + i * 0x101010), BlendMode.src);
      final png = await (await r.endRecording().toImage(400, 600)).toByteData(format: ui.ImageByteFormat.png);
      pages.add(FilePage(File('${d.path}/p$i.png')..writeAsBytesSync(png!.buffer.asUint8List())));
    }
  });
  app.settings
    ..set('ui.style', style)
    ..set('nav.frosted', frosted)
    ..set('reader.modeStrip', 'ltr');
  final ios = style == 'ios';
  await t.pumpWidget(MaterialApp(
    // As buildTheme: iOS style makes the platform iOS, otherwise the device's own.
    theme: ThemeData(platform: ios ? TargetPlatform.iOS : device ?? TargetPlatform.android),
    home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Moon River', pages: 3), pages: pages),
  ));
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(milliseconds: 50));
  }
  await t.tapAt(const Offset(195, 422));
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

// Material's adaptive slider draws Cupertino's, which material_ui doesn't export.
final appleSlider = find.byWidgetPredicate((w) => w.runtimeType.toString() == 'CupertinoSlider');

void main() {
  testWidgets('iOS style: frosted islands, Apple’s slider, centred title, icon tools with names', (t) async {
    await open(t, style: 'ios');
    // Back, title, settings, slider, tools, auto-advance: six islands, one blur pass.
    final glass = find.byType(BackdropFilter);
    expect(glass, findsNWidgets(6));
    for (final e in glass.evaluate()) {
      expect(find.ancestor(of: find.byWidget(e.widget), matching: find.byType(BackdropGroup)), findsOneWidget);
    }
    expect(find.ancestor(of: find.byType(BackButton), matching: find.byType(GlassGroup)), findsOneWidget);
    expect(find.ancestor(of: find.byTooltip('Reader settings'), matching: find.byType(GlassGroup)), findsOneWidget);
    // Auto-advance in its own circle beside the tools, as Search beside the tab bar.
    final auto = find.ancestor(of: find.byTooltip('Start auto-advance'), matching: find.byType(GlassGroup));
    expect(t.getSize(auto), const Size.square(Glass.toolbar));
    expect(t.getCenter(auto).dy, closeTo(t.getCenter(find.byTooltip('Rotation')).dy, .5));
    expect(t.getRect(auto).right, 390 - Glass.margin);
    expect(appleSlider, findsOneWidget);
    expect(find.text('Page 1 of 3'), findsOneWidget);
    expect(t.getCenter(find.text('Page 1 of 3')).dy, closeTo(t.getCenter(appleSlider).dy, 1), reason: 'in the slider’s capsule');
    expect(t.widget<Text>(find.text('Moon River')).textAlign, TextAlign.center);
    expect(t.getCenter(find.text('Moon River')).dx, closeTo(195, 1));
    // No labels under the tools; each one still says what it is.
    expect(find.text('Rotation'), findsNothing);
    expect(find.byTooltip('Rotation'), findsOneWidget);
    expect(find.byTooltip('Reading mode'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('iOS style: a tap on the page between the islands still hides them', (t) async {
    await open(t, style: 'ios');
    expect(find.byType(GlassGroup), findsWidgets);
    await t.tapAt(const Offset(195, 422));
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(GlassGroup), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('iOS style with frosted bars off: solid bars', (t) async {
    await open(t, style: 'ios', frosted: false);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(appleSlider, findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Android style keeps its bars', (t) async {
    await open(t, style: 'material');
    expect(find.byType(BackdropFilter), findsNothing);
    expect(appleSlider, findsNothing);
    expect(find.text('Rotation'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an iPhone set to Android style keeps Material’s slider', (t) async {
    await open(t, style: 'material', device: TargetPlatform.iOS);
    expect(appleSlider, findsNothing);
    expect(find.byType(Slider), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
