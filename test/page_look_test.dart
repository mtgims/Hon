// Pages trimmed, in other colors, dimmed and warmed, and the panel that sets it.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/page_tone.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/kit/kit.dart' show AppSwitch, Spinner;
import 'package:hon/ui/page_look.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'reader_decode_test.dart' show load;

/// [n] pages of 800 x 1200 with a drawing from 160, 120 to 720, 1080 on white paper: a border of a
/// fifth at the left, a tenth above, below and at the right.
Future<List<LocalPage>> scans(WidgetTester t, int n) async {
  late List<LocalPage> files;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.deleteSync(recursive: true));
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    final page = img.fill(img.Image(width: 800, height: 1200), color: img.ColorRgb8(255, 255, 255));
    img.fillRect(page, x1: 160, y1: 120, x2: 719, y2: 1079, color: img.ColorRgb8(90, 20, 160));
    final png = img.encodePng(page);
    files = [for (var i = 0; i < n; i++) FilePage(await File('${d.path}/$i.png').writeAsBytes(png))];
  });
  app.settings
    ..set('theme.motion', 'off')
    ..set('reader.double', 'never')
    ..set('reader.modeStrip', 'ltr');
  return files;
}

final book = Gallery(source: 'local', id: 'scan', title: 'Scan', pages: 3);

void main() {
  Future<void> open(WidgetTester t, {Size size = const Size(1000, 800), String layout = 'desktop', Map<String, Object> set = const {}, void Function(int frame)? each, Gallery? of, Future<void> Function()? first}) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final files = await scans(t, 3);
    app.settings.set('ui.layout', layout);
    set.forEach(app.settings.set);
    if (first != null) await t.runAsync(first);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(of ?? book, pages: files)));
    for (var i = 0; each != null && i < 40; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
      each(i);
    }
    await load(t);
  }

  /// Until [page] shows, its borders found.
  Future<void> shown(WidgetTester t, Finder page) async {
    for (var i = 0; i < 20 && page.evaluate().isEmpty; i++) {
      await load(t);
    }
    await load(t);
  }

  Finder page(int i) => find.descendant(of: find.byKey(ValueKey('local:scan#$i-0')), matching: find.byType(PagePicture));
  PagePicture picture(WidgetTester t, int i) => t.widget(page(i));

  testWidgets('a trimmed page shows once, already trimmed and sharp', (t) async {
    final seen = <(int, Rect)>{};
    await open(t, set: {'reader.trim': true, 'reader.fit': 'width'}, each: (_) {
      if (page(0).evaluate().isNotEmpty) seen.add((picture(t, 0).image.width, picture(t, 0).part));
    });
    expect(seen, hasLength(1));
    final (width, part) = seen.single;
    // The border less a hundredth, to the pixel of the small copy it is looked for on.
    for (final (at, wanted) in [(part.left, .19), (part.top, .09), (part.right, .91), (part.bottom, .91)]) {
      expect(at, closeTo(wanted, .006));
    }
    expect(width, 800, reason: 'more than the 256 of the small copy');
    // .72 of 800 wide and .82 of 1200 high, 1000 wide on the screen.
    expect(t.getSize(page(0)).height, closeTo(1000 * 984 / 576, 25));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('trimmed while it is read, the page stays in sight', (t) async {
    await open(t);
    expect(picture(t, 0).part, PagePicture.whole);
    app.settings.pickTrim(book, true);
    for (var i = 0; i < 30; i++) {
      await t.pump();
      expect(page(0), findsOneWidget);
      expect(picture(t, 0).image.width, greaterThan(256));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(picture(t, 0).part.left, closeTo(.19, .006));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('two trimmed pages side by side still meet where they are joined', (t) async {
    await open(t, set: {'reader.trim': true, 'reader.double': 'always', 'reader.coverAlone': false});
    await shown(t, page(0));
    await shown(t, page(1));
    expect(picture(t, 0).part.right, 1);
    expect(picture(t, 1).part.left, 0);
    expect(picture(t, 0).part.top, picture(t, 1).part.top);
    expect(picture(t, 0).part.top, closeTo(.09, .006));
    expect(picture(t, 0).alignment, Alignment.centerRight);
    expect(picture(t, 1).alignment, Alignment.centerLeft);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('continuous scroll shows pages whole', (t) async {
    await open(t, set: {'reader.trim': true, 'reader.mode': 'webtoon'});
    expect(picture(t, 0).part, PagePicture.whole);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page whose file is gone says so with trimming on, and Retry shows it', (t) async {
    await open(t, set: {'reader.trim': true});
    await t.pumpWidget(const SizedBox());
    final gone = File('${Directory.systemTemp.path}/hon-gone-${DateTime.now().microsecondsSinceEpoch}.png');
    addTearDown(() => gone.existsSync() ? gone.deleteSync() : null);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'gone', title: 'Gone', pages: 1), pages: [FilePage(gone)])));
    await load(t);
    expect(find.text('Retry'), findsOneWidget);
    await t.runAsync(() => gone.writeAsBytes(img.encodePng(img.Image(width: 300, height: 400))));
    await t.tap(find.text('Retry'));
    await shown(t, find.byType(PagePicture));
    expect(find.byType(PagePicture), findsOneWidget);
    expect(find.byType(Spinner), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  test('gray, inverted, dimmed and warm colors', () {
    List<int> through(List<int> rgb, {String tone = 'original', double dim = 0, double warm = 0}) {
      final m = toneMatrix(tone: tone, dim: dim, warm: warm)!;
      return [for (var r = 0; r < 3; r++) (m[r * 5] * rgb[0] + m[r * 5 + 1] * rgb[1] + m[r * 5 + 2] * rgb[2] + m[r * 5 + 4]).round()];
    }

    expect(toneMatrix(), isNull);
    expect(through([255, 0, 0], tone: 'gray'), [54, 54, 54]);
    expect(through([255, 255, 255], tone: 'gray'), [255, 255, 255]);
    expect(through([255, 10, 0], tone: 'inverted'), [0, 245, 255]);
    expect(through([200, 100, 40], dim: .5), [100, 50, 20]);
    expect(through([200, 200, 200], warm: 1), [200, 150, 70]);
    expect(through([255, 255, 255], tone: 'inverted', dim: .5), [0, 0, 0]);
  });

  testWidgets('dimming and warming reach the page and the background, and other titles too', (t) async {
    await open(t, set: {'reader.background': 0xFFFFFFFF, 'reader.dim': 50.0});
    expect(picture(t, 0).colors, readerColors(app.settings));
    final back = t.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor!;
    expect((back.r, back.g, back.b), (.5, .5, .5));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the panel sets the title it is opened for, a single gallery too', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await load(t);
    await t.tap(find.byTooltip('Page look'));
    await load(t);
    await t.tap(find.descendant(of: find.byKey(const ValueKey('own reader.trim')), matching: find.byType(AppSwitch)));
    await load(t);
    expect(app.settings.trimFor(book), isTrue);
    expect(app.settings.b('reader.trim'), isFalse);
    expect(picture(t, 0).part.left, closeTo(.19, .006));
    app.settings.pickTone(book, 'gray');
    await load(t);
    expect(app.settings.s('reader.tone'), 'original');
    expect(picture(t, 0).colors, readerColors(app.settings, tone: 'gray'));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await load(t);
    expect(find.byType(PageLook), findsNothing);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final layout in ['desktop', 'touch']) {
    testWidgets("the reader's bars have the color of the cover, unless turned off ($layout)", (t) async {
      final red = [for (var i = 0; i < 32 * 32; i++) ...const [200, 30, 40, 255]];
      await open(t,
          layout: layout,
          size: layout == 'touch' ? const Size(390, 844) : const Size(1000, 800),
          of: Gallery(source: 'local', id: 'red', title: 'Red', thumb: 'red', pages: 3),
          first: () => app.coverColors.of('red', () async => (rgba: ByteData.sublistView(Uint8List.fromList(red)), width: 32, height: 32)));
      if (layout == 'touch') {
        await t.tapAt(const Offset(195, 420));
        await t.pump(const Duration(milliseconds: 400));
      } else {
        await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      }
      await load(t);
      Color bars() => Theme.of(t.element(find.byIcon(Icons.tonality))).colorScheme.primary;
      final page = Theme.of(t.element(find.byType(PagePicture).first)).colorScheme.primary;
      expect(bars(), isNot(page));
      expect(HSLColor.fromColor(bars()).hue, anyOf(lessThan(30), greaterThan(330)));
      app.settings.set('reader.accent', false);
      await t.pump();
      expect(bars(), page);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('on a phone its sheet leaves the page as light as it is', (t) async {
    await open(t, size: const Size(390, 844), layout: 'touch');
    await t.tapAt(const Offset(195, 420));
    await t.pump(const Duration(milliseconds: 400));
    await load(t);
    await t.tap(find.text('Look'));
    await load(t);
    expect(find.byType(PageLook), findsOneWidget);
    expect(t.widgetList<ModalBarrier>(find.byType(ModalBarrier)).map((b) => b.color?.a ?? 0), everyElement(0));
    expect(t.getRect(find.byType(PageLook)).top, greaterThan(844 * .4));
    await t.pumpWidget(const SizedBox());
  });
}
