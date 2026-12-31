// A page's own menu: which page it is for, what it saves and fetches, and the gestures beside it.
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/naming.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'reader_double_tap_test.dart' show doubleTap;
import 'reading_mode_test.dart' show start;
import 'touch_test.dart' show ChapterSource;

class _Pages extends ChapterSource {
  final int port;
  _Pages(this.port);
  @override
  String get id => 'plain';
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async => Uri.parse('http://127.0.0.1:$port/$index.png');
}

Future<void> load(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  const files = MethodChannel('hon/files');
  late List<MethodCall> calls;
  late List<Uint8List> pngs;
  String? place;

  /// Pages of 400 × 568 on a phone, each of its own colour.
  Future<void> open(WidgetTester t, {Size size = const Size(400, 800), Map<String, Object> set = const {}}) async {
    await start(t);
    t.view.physicalSize = size;
    calls = [];
    place = 'Download/page.png';
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (c) async {
      calls.add(c);
      return place;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null));
    set.forEach(app.settings.set);
    late List<LocalPage> pages;
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      pngs = [for (var i = 0; i < 5; i++) img.encodePng(img.Image(width: 400, height: 568)..clear(img.ColorRgb8(i * 40, 0, 0)))];
      pages = [for (final (i, b) in pngs.indexed) FilePage(File('${d.path}/$i.png')..writeAsBytesSync(b))];
    });
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'none', id: 'menu', title: 'Moon/River', pages: 5, chapter: 'c3', chapterTitle: 'Chapter 3'), pages: pages)));
    await load(t);
  }

  Future<void> save(WidgetTester t) async {
    await t.tap(find.text('Save page…'));
    await load(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  }

  testWidgets('a held page is saved as its file is, named by title, chapter and page', (t) async {
    await open(t);
    await t.longPressAt(const Offset(200, 400));
    await load(t);
    expect(find.text('Page 1 of 5'), findsOneWidget);
    expect(find.text('Load again'), findsNothing, reason: 'it is a file here');
    await save(t);
    final args = calls.single.arguments as Map;
    expect((args['name'], args['mime']), ('Moon_River - Chapter 3 - 001.png', 'image/png'));
    expect(args['bytes'], pngs[0]);
    expect(find.text('Saved to Download/page.png'), findsOneWidget);
    await close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a held page is shared on a phone as its file is, under the name it would be saved with', (t) async {
    await open(t);
    await t.longPressAt(const Offset(200, 400));
    await load(t);
    await t.tap(find.text('Share…'));
    await load(t);
    final args = calls.single.arguments as Map;
    expect((calls.single.method, args['name'], args['mime']), ('share', 'Moon_River - Chapter 3 - 001.png', 'image/png'));
    expect(args['bytes'], pngs[0]);
    expect(find.byType(SnackBar), findsNothing);
    await close(t);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('a computer saves pages and has no share sheet', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await load(t);
    expect(find.text('Save page…'), findsOneWidget);
    expect(find.text('Share…'), findsNothing);
    Navigator.of(t.element(find.text('Save page…'))).pop();
    await load(t);
    await close(t);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('backing out of the save says nothing', (t) async {
    await open(t);
    place = null;
    await t.longPressAt(const Offset(200, 400));
    await load(t);
    await save(t);
    expect(calls, hasLength(1));
    expect(find.byType(SnackBar), findsNothing);
    await close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('of two pages side by side it is the one under the finger, right to left too', (t) async {
    await open(t, size: const Size(1200, 800), set: {'reader.double': 'always', 'reader.coverAlone': false});
    for (final (mode, x, n) in [('ltr', 400.0, 1), ('ltr', 800.0, 2), ('rtl', 400.0, 2), ('rtl', 800.0, 1)]) {
      app.settings.pickMode(Gallery(source: 'none', id: 'menu', title: '', chapter: 'c3'), mode);
      await load(t);
      await t.longPressAt(Offset(x, 400));
      await load(t);
      expect(find.text('Page $n of 5'), findsOneWidget, reason: '$mode at $x');
      Navigator.of(t.element(find.text('Save page…'))).pop();
      await load(t);
    }
    await close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('pages side by side are paired one later from the Pages menu, the page stays, and the title keeps it', (t) async {
    await open(t, size: const Size(1200, 800), set: {'reader.double': 'always', 'reader.coverAlone': true});
    final g = Gallery(source: 'none', id: 'menu', title: '', chapter: 'c3');
    Future<Set<int>> shown() async {
      final out = <int>{};
      for (final x in [400.0, 800.0]) {
        await t.longPressAt(Offset(x, 400));
        await load(t);
        out.add([for (var n = 1; n <= 5; n++) if (find.text('Page $n of 5').evaluate().isNotEmpty) n].single);
        Navigator.of(t.element(find.text('Save page…'))).pop();
        await load(t);
      }
      return out;
    }

    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load(t);
    expect(await shown(), {2, 3});
    await t.tapAt(const Offset(600, 400));
    await load(t);
    await t.tap(find.text('Two pages'));
    await load(t);
    await t.tap(find.text('Shift pages by one'));
    await load(t);
    await t.tapAt(const Offset(600, 400));
    await load(t);
    expect(await shown(), {1, 2});
    expect(app.settings.coverAloneFor(g), isFalse);
    expect(app.settings.b('reader.coverAlone'), isTrue, reason: 'other titles stay as they were');

    await t.sendKeyEvent(LogicalKeyboardKey.keyS);
    await load(t);
    expect(await shown(), {2, 3});
    expect(app.settings.raw('seriesCovers'), isNull);
    app.settings.set('reader.double', 'never');
    await load(t);
    await t.tapAt(const Offset(600, 400));
    await load(t);
    await t.tap(find.text('One page'));
    await load(t);
    // There, though it does nothing until two pages are on.
    await t.tap(find.text('Shift pages by one'));
    await load(t);
    expect(app.settings.raw('seriesCovers'), isNull);
    await t.tap(find.text('Two pages'));
    await load(t);
    expect(app.settings.pagesFor(g), 'always');
    await close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the Pages menu of a computer has two pages by name, and the key says what it needs', (t) async {
    await open(t, size: const Size(1400, 900), set: {'ui.layout': 'desktop'});
    final g = Gallery(source: 'none', id: 'menu', title: '', chapter: 'c3');
    await t.sendKeyEvent(LogicalKeyboardKey.keyS);
    await load(t);
    expect(find.text('Only pages side by side can be shifted'), findsOneWidget);
    expect(app.settings.raw('seriesCovers'), isNull);
    await t.tap(find.text('Two pages'));
    await load(t);
    expect(app.settings.pagesFor(g), 'always');
    await t.sendKeyEvent(LogicalKeyboardKey.keyS);
    await load(t);
    expect(app.settings.coverAloneFor(g), isFalse);

    app.settings.pickPages(g, 'never');
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await load(t);
    await t.tap(find.byTooltip('Pages'));
    await load(t);
    await t.tap(find.text('Two pages'));
    await load(t);
    expect(app.settings.pagesFor(g), 'always');
    await close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('right-clicked on a strip it is the page there, and the key opens it too', (t) async {
    await open(t, size: const Size(800, 1300), set: {'ui.layout': 'desktop', 'reader.mode': 'webtoon', 'reader.maxWidth': 50.0});
    // Pages of 400 × 568, one under the other: the third starts at 1136.
    await t.tapAt(const Offset(400, 1200), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await load(t);
    expect(find.text('Page 3 of 5'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await load(t);
    await t.tapAt(const Offset(50, 1200), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await load(t);
    expect(find.text('Save page…'), findsNothing, reason: 'beside the pages');
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await load(t);
    expect(find.text('Page 1 of 5'), findsOneWidget);
    await close(t);
  });

  testWidgets('two fingers resting are a pinch, a moving one scrolls, and a double tap zooms', (t) async {
    await open(t);
    final a = await t.startGesture(const Offset(150, 400)), b = await t.startGesture(const Offset(250, 400), pointer: 7);
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Save page…'), findsNothing);
    await a.moveBy(const Offset(-60, 0));
    await b.moveBy(const Offset(60, 0));
    await a.up();
    await b.up();
    await load(t);
    double zoom() => t.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first).transformationController!.value.getMaxScaleOnAxis();
    expect(zoom(), greaterThan(1));
    await doubleTap(t, const Offset(200, 400));
    await load(t);
    expect(zoom(), 1);
    final c = await t.startGesture(const Offset(300, 400));
    await c.moveBy(const Offset(-40, 0));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Save page…'), findsNothing);
    await c.up();
    await close(t);
  });

  testWidgets('Load again asks the site once for that page and shows what comes', (t) async {
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    await start(t);
    final asked = <String>[];
    var height = 200;
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(r.uri.path);
        r.response
          ..headers.contentType = ContentType('image', 'png')
          ..add(img.encodePng(img.Image(width: 400, height: height)));
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    app.sources['plain'] = _Pages(server.port);
    app.settings.set('reader.fit', 'width');
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'plain', id: 'again', title: 'Again', pages: 3))));
    await load(t);
    expect(asked, unorderedEquals(['/0.png', '/1.png', '/2.png']));
    double high() => t.getSize(find.byType(PagePicture).first).height;
    Future<void> until(double h) async {
      for (var i = 0; i < 10 && (find.byType(PagePicture).evaluate().isEmpty || (high() - h).abs() > .1); i++) {
        await load(t);
      }
      expect(high(), closeTo(h, .1));
    }

    await until(187.5);
    asked.clear();
    height = 400;
    await t.longPressAt(t.getCenter(find.byType(PagePicture).first));
    await load(t);
    await t.tap(find.text('Load again'));
    await until(375);
    expect(asked, ['/0.png']);
    await close(t);
  });

  test('a page’s file name says its kind by what is in it, and keeps its number however long the title', () {
    final g = Gallery(source: 'none', id: 'x', title: 'One shot', pages: 1200);
    expect(pageFileName(g, 4, [0xFF, 0xD8, 0xFF]), 'One shot - 0005.jpg');
    expect(pageFileName(g, 4, [1, 2, 3]), 'One shot - 0005');
    final long = Gallery(source: 'none', id: 'x', title: '長' * 200, pages: 9);
    expect(pageFileName(long, 8, [0xFF, 0xD8, 0xFF]), endsWith(' - 009.jpg'));
  });
}
