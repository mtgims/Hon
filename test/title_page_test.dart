import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/cover_colors.dart' show CoverPixels;
import 'package:hon/core/library_item.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/title_page.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/widgets.dart';
import 'package:hon/ui/tokens.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'support/fake_site.dart';
import 'touch_test.dart' show ChapterSource;

/// A series whose own page has its cover at another address than the list's.
class _Site extends ChapterSource {
  _Site([this.cover = 'full']);
  final String cover;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => title(cover);
}

/// A cover that never comes in.
class _Loading extends ImageProvider<_Loading> {
  @override
  Future<_Loading> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(_Loading key, ImageDecoderCallback decode) => OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
}

Gallery title(String thumb) => Gallery(source: 'ch', id: 'moon', title: 'Moon', kind: 'series', thumb: thumb, chapters: [Chapter(id: 'c1', title: 'One', number: 1, pages: 4)]);

CoverPixels rgba(int r, int g, int b) =>
    (rgba: ByteData.sublistView(Uint8List.fromList([for (var i = 0; i < 100; i++) ...[r, g, b, 255]])), width: 10, height: 10);

bool isRed(Color c) {
  final HSVColor(:hue, :saturation) = HSVColor.fromColor(c);
  return saturation > .15 && (hue < 30 || hue > 330);
}

/// A cover all one deep red.
Uint8List redCover() => img.encodePng(img.Image(width: 40, height: 56)..clear(img.ColorRgb8(200, 30, 40)));

Widget page(Uint8List cover, {List<TitleTab>? tabs, ScrollController? scroll, Widget? tags, List<TitleFigure> figures = const [TitleFigure('40 chapters', bold: '40')], Brightness brightness = Brightness.dark}) => MaterialApp(
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2050E0), brightness: brightness)),
      home: CoverTheme(colors: ('red', MemoryImage(cover)), child: Scaffold(
        body: TitlePage(
          title: 'Moonlit Garden',
          cover: (context, box, fit, {blurred = false}) => Image.memory(cover, fit: fit),
          figures: figures,
          buttons: Builder(builder: (context) => FilledButton(onPressed: () {}, child: const Text('Read'))),
          controller: scroll,
          tags: tags,
          tabs: tabs ??
              [
                TitleTab('About', (_) => [SliverToBoxAdapter(child: Column(children: [for (var i = 0; i < 60; i++) Text('line $i')]))]),
                TitleTab('Similar', (_) => const [SliverToBoxAdapter(child: Text('similar titles'))]),
              ],
        ),
      )),
    );

Color accent(WidgetTester t) => Theme.of(t.element(find.text('Read'))).colorScheme.primary;

Future<void> colours(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
  // What's on a Material fades to its new colours.
  await t.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets("the page's accent comes from its cover, unless turned off", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final cover = redCover();
    await t.pumpWidget(page(cover));
    final theme = accent(t);
    await colours(t);
    final red = HSLColor.fromColor(accent(t));
    expect(accent(t), isNot(theme));
    expect(red.hue, anyOf(lessThan(30), greaterThan(330)), reason: 'a red, from the red cover');
    expect(Theme.of(t.element(find.text('Read'))).colorScheme.surface, ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2050E0), brightness: Brightness.dark)).colorScheme.surface,
        reason: 'only the accent changes, not the page');

    app.settings.set('detail.coverColors', false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(accent(t), ColorScheme.fromSeed(seedColor: const Color(0xFF2050E0), brightness: Brightness.dark).primary);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page opened from its cover in a list has the accent from its first frame', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final cover = redCover();
    await t.pumpWidget(MaterialApp(home: CoverImage(MemoryImage(cover), colorKey: 'red')));
    await colours(t);
    await t.pump(app.coverColors.rest);
    await colours(t);
    await t.pumpWidget(page(cover));
    expect(isRed(accent(t)), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page opened while its row still draws the cover before has the accent of that one', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    Widget row(ImageProvider cover, String key) => MaterialApp(home: CoverImage(cover, colorKey: key, gaplessPlayback: true));
    await t.pumpWidget(row(MemoryImage(redCover()), 'red'));
    await colours(t);
    await t.pump(app.coverColors.rest);
    await colours(t);
    final coming = _Loading();
    await t.pumpWidget(row(coming, 'another source'));
    await t.pumpWidget(MaterialApp(home: CoverTheme(colors: ('another source', coming), child: Builder(builder: (c) => Text('page', style: TextStyle(color: Theme.of(c).colorScheme.primary))))));
    expect(isRed(t.widget<Text>(find.text('page')).style!.color!), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a page opened before any cover is in has no accent until it has its cover's", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.pumpWidget(page(redCover()));
    final built = t.element(find.text('Read'));
    expect(HSVColor.fromColor(accent(t)).saturation, lessThan(.05));
    await colours(t);
    expect(isRed(accent(t)), isTrue);
    expect(t.element(find.text('Read')), same(built), reason: 'the page is not built anew for it');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a page whose cover can't be had gets the theme's accent", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.pumpWidget(page(Uint8List.fromList([1, 2, 3])));
    await colours(t);
    t.takeException();
    expect(accent(t), ColorScheme.fromSeed(seedColor: const Color(0xFF2050E0), brightness: Brightness.dark).primary);
    await t.pumpWidget(const SizedBox());
  });

  for (final key in ['local:/books/moon', 'small']) {
    testWidgets("a saved title opened before its list rested takes the accent from the list's cover ($key)", (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
      app.sources['ch'] = _Site();
      // Never at rest, and the saved cover can't be read.
      final gone = app.coverColors.soon(key, () async => rgba(200, 30, 40));
      await t.pumpWidget(MaterialApp(home: DetailScreen(title('small'), item: LibraryItem(title('small'), '/books/moon', DateTime(2026)))));
      await t.runAsync(() async {
        for (var i = 0; !app.coverColors.known(key).$1 && i < 200; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await t.pump();
      expect(isRed(Theme.of(t.element(find.text('About').first)).colorScheme.primary), isTrue);
      gone();
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets("a saved title's page has the accent from its first frame, before its files are looked at", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.runAsync(() => app.coverColors.of('local:/books/moon', () async => rgba(200, 30, 40)));
    app.sources['ch'] = _Site();
    await t.pumpWidget(MaterialApp(home: DetailScreen(title('small'), item: LibraryItem(title('small'), '/books/moon', DateTime(2026)))));
    expect(isRed(Theme.of(t.element(find.text('About').first)).colorScheme.primary), isTrue);
    final buttons = find.byWidgetPredicate((w) => w is FilledButton).evaluate();
    expect(buttons, isNotEmpty);
    expect([for (final b in buttons) isRed(Theme.of(b).colorScheme.primary)], everyElement(isTrue), reason: 'those floating over the page too');
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title whose cover the site refuses this network says so, and Retry asks for it again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    HttpOverrides.global = null;
    var refuses = true, asked = 0;
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) {
        asked++;
        r.response.persistentConnection = false;
        if (refuses) {
          r.response
            ..statusCode = 403
            ..write(FakeSite.refusal);
        } else {
          r.response.add(redCover());
        }
        r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    final address = 'http://127.0.0.1:${server.port}/cover.png';
    app.sources['ch'] = _Site(address);
    await t.pumpWidget(MaterialApp(home: DetailScreen(title(address))));
    const why = 'The site refuses this network: try without a VPN, or another one';
    await colours(t);
    expect(find.text(why), findsOneWidget);
    expect(asked, 1, reason: 'asking again at once is no use');
    refuses = false;
    await t.tap(find.text('Retry'));
    await colours(t);
    expect(find.text(why), findsNothing);
    expect(asked, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("the accent stays when the site's page has the cover at another address", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.runAsync(() => app.coverColors.of('small', () async => rgba(200, 30, 40)));
    await t.runAsync(() => app.coverColors.of('full', () async => rgba(30, 60, 200)));
    app.sources['ch'] = _Site();
    await t.pumpWidget(MaterialApp(home: DetailScreen(title('small'))));
    Color now() => Theme.of(t.element(find.text('About').first)).colorScheme.primary;
    final first = now();
    expect(isRed(first), isTrue);
    await t.pump(const Duration(milliseconds: 500));
    await t.pump(const Duration(milliseconds: 500));
    expect(now(), first);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('on Android the tabs move into the bar as they reach it, and a switch starts the content under it', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(page(redCover(), scroll: scroll));
    await t.pump();
    expect(find.text('Similar'), findsOneWidget, reason: 'the bar has no tabs at the top');
    scroll.jumpTo(2000);
    await t.pump();
    final inBar = find.text('Similar').hitTestable();
    expect(inBar, findsOneWidget, reason: 'the ones in the bar, over those scrolled under it');
    expect(t.getRect(inBar).bottom, lessThanOrEqualTo(kToolbarHeight + 1), reason: 'in the bar');
    expect(find.text('Moonlit Garden').hitTestable(), findsNothing, reason: 'the tabs take the title\'s place');

    await t.tap(inBar);
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Similar').hitTestable()).bottom, lessThanOrEqualTo(kToolbarHeight + 1), reason: 'still in the bar');
    expect(t.getRect(find.text('similar titles')).top, greaterThanOrEqualTo(kToolbarHeight), reason: 'the new tab starts under the bar');
    expect(t.getRect(find.text('similar titles')).top, lessThan(kToolbarHeight + 40));

    scroll.jumpTo(0);
    await t.pump();
    expect(find.text('Similar'), findsOneWidget, reason: 'back at the top, only the page\'s own');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('on Android, scrolled past the title, the cover is still there and no bar covers the page before the buttons reach it', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(page(redCover(), scroll: scroll));
    await t.pump();
    final tabsTop = t.getRect(find.text('Similar')).top;
    // Past the cover's height, the buttons above the tabs just below the bar: the cover, scrolling
    // at half speed, is still on screen.
    scroll.jumpTo(tabsTop - kToolbarHeight - 95);
    expect(scroll.offset, greaterThan(t.getSize(find.byType(TitlePage)).width * 1.15));
    await t.pump();
    expect(find.byType(Image), findsWidgets, reason: 'the cover is still drawn');
    final scheme = Theme.of(t.element(find.byType(TitlePage))).colorScheme;
    final covering = find.byWidgetPredicate((w) =>
        (w is ColoredBox && w.color == scheme.surfaceContainer) ||
        (w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).gradient != null && t.widgetList(find.ancestor(of: find.byWidget(w), matching: find.byType(Opacity))).any((o) => (o as Opacity).opacity > 0)));
    expect(find.descendant(of: find.byType(AnnotatedRegion<SystemUiOverlayStyle>), matching: covering), findsNothing, reason: 'no bar yet');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('scrolled to its tabs, a short page keeps them in the bar when the text above them grows', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final tabs = [
      TitleTab('Chapters', (_) => const [SliverToBoxAdapter(child: Text('Chapter 1'))]),
      TitleTab('About', (_) => const [SliverToBoxAdapter(child: Text('about it'))]),
    ];
    await t.pumpWidget(page(redCover(), scroll: scroll, tabs: tabs, tags: const Text('fantasy\ncomedy\nwitches\ncats\npotions')));
    await t.pump();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
    Rect ownTabs() => t.getRect(find.text('About', skipOffstage: false).last);
    expect(ownTabs().bottom, lessThanOrEqualTo(kToolbarHeight), reason: "the page's own are under the bar");
    t.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    expect(ownTabs().bottom, lessThanOrEqualTo(kToolbarHeight), reason: 'still, not half under it');
    await t.pumpWidget(const SizedBox());
  });

  for (final (style, width) in [('material', 328.0), ('ios', 328.0), ('material', 218.0), ('ios', 218.0)]) {
    testWidgets("a title page's floating buttons keep to one row, the rest in a menu ($style, ${width.toInt()})", (t) async {
      await start(t, layout: 'touch', size: const Size(360, 640), style: style);
      final pressed = <String>[];
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Center(
                  child: SizedBox(
                      width: width,
                      child: TitleButtons(floating: true, main: FilledButton(onPressed: () {}, child: const Text('Go')), side: [
                        for (final (i, s) in ['Download', 'Saved', 'In library', 'Favorite'].indexed)
                          TitleButton(Icon([Icons.download, Icons.download_done, Icons.bookmark, Icons.favorite][i]), s, (_) => pressed.add(s)),
                      ]))))));
      expect(t.getSize(find.byType(TitleButtons)).height, lessThanOrEqualTo(60), reason: 'one row');
      expect(t.getSize(find.widgetWithText(FilledButton, 'Go')).width, greaterThanOrEqualTo(140));
      expect(t.takeException(), isNull);
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      await t.tap(find.text('Favorite'));
      await t.pumpAndSettle();
      expect(pressed, ['Favorite']);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('in the iOS style the tabs stay under the bar, which fades the content out and shows the title in a capsule', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(page(redCover(), scroll: scroll));
    await t.pump();
    final tabs = find.text('Similar');
    final before = t.getRect(tabs).top;
    scroll.jumpTo(2000);
    await t.pump();
    final pinned = t.getRect(tabs).top;
    expect(pinned, lessThan(before));
    expect(pinned, greaterThan(Glass.bar), reason: 'under the bar, not behind it');
    final title = find.text('Moonlit Garden').last;
    expect(find.ancestor(of: title, matching: find.byType(BackdropFilter)), findsOneWidget, reason: 'on glass');

    await t.tap(tabs);
    await t.pumpAndSettle();
    expect(t.getRect(tabs).top, pinned, reason: 'the tabs stay where they are');
    expect(t.getRect(find.text('similar titles')).top, greaterThan(pinned), reason: 'the new tab starts under them');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a figure that has nothing to say is left out, and one page has no tabs to pick', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.pumpWidget(page(redCover(), tabs: [TitleTab('About', (_) => const [SliverToBoxAdapter(child: Text('all of it'))])]));
    await t.pump();
    expect(find.text('About'), findsNothing);
    expect(find.text('all of it'), findsOneWidget);
    expect(find.text('40 chapters', findRichText: true), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the figures are one line, their numbers bold; too many for the width are drawn smaller, never on a line of their own', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    const figures = [
      TitleFigure('3.6', bold: '3.6', icon: Icons.star_rounded, spoken: 'Score: 3.6'),
      TitleFigure('20 chapters', bold: '20'),
      TitleFigure('2026', bold: '2026'),
      TitleFigure('10 names', bold: '10'),
    ];
    await t.pumpWidget(page(redCover(), figures: figures));
    await t.pump();
    Finder shown(TitleFigure f) => find.textContaining(f.text, findRichText: true);
    final tops = {for (final f in figures) t.getCenter(shown(f)).dy};
    expect(tops, hasLength(1), reason: 'one line');
    final chapters = t.widget<RichText>(find.text('20 chapters', findRichText: true));
    FontWeight? weight;
    chapters.text.visitChildren((s) {
      if (s is TextSpan && s.text == '20') weight = s.style?.fontWeight;
      return true;
    });
    expect(weight, FontWeight.w700);
    expect(t.getRect(find.byIcon(Icons.star_rounded)).left, 20, reason: 'from the start, star first');
    expect(t.getRect(shown(figures.first)).left, greaterThan(t.getRect(find.byIcon(Icons.star_rounded)).right));
    expect(t.getRect(find.text('10 names', findRichText: true)).right, closeTo(390 - 20, 1), reason: 'to the end');
    expect(find.bySemanticsLabel('Score: 3.6'), findsOneWidget);

    app.settings.set('theme.textScale', 2.0);
    await t.pumpAndSettle();
    expect({for (final f in figures) t.getCenter(shown(f)).dy}, hasLength(1), reason: 'still one line');
    expect(t.getRect(find.text('10 names', findRichText: true)).right, lessThanOrEqualTo(390 - 20 + .5));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  test('counts too long for a figure are shortened', () {
    expect(shortCount(950), '950');
    expect(shortCount(1234), '1.2k');
    expect(shortCount(56789), '57k');
    expect(shortCount(4100000), '4.1M');
  });

  testWidgets("a tap on a series' cut title shows all of it; it doesn't start reading, as the cover behind it does", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    const long = 'The Lamplighter of the Seventh Harbour Who Was Sent Away in Winter and Came Back With a Borrowed Name and Three Hundred Candles';
    var read = 0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: TitlePage(title: long, cover: (_, _, _, {blurred = false}) => const ColoredBox(color: Colors.red), onCoverTap: () => read++, tabs: const []))));
    await t.pump();
    await t.tap(find.text(long).hitTestable().last);
    await t.pump();
    expect(find.byWidgetPredicate((w) => w is SelectableText && w.data == long), findsOneWidget);
    await t.tap(find.byType(FoldTitle));
    await t.pump(const Duration(seconds: 1));
    expect(find.byWidgetPredicate((w) => w is SelectableText && w.data == long), findsNothing, reason: 'cut again');
    expect(read, 0);
    await t.tapAt(t.getTopLeft(find.byType(FoldTitle)) - const Offset(-40, 40));
    await t.pump(const Duration(seconds: 1));
    expect(read, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('pulled down past its top, the cover grows with the page and still fades out at its end', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    final scroll = ScrollController(), shot = GlobalKey();
    addTearDown(scroll.dispose);
    await t.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, platform: TargetPlatform.iOS),
        home: Scaffold(
          body: TitlePage(
            title: 'Moonlit Garden',
            look: CoverLook.poster,
            cover: (context, box, fit, {blurred = false}) => const ColoredBox(color: Colors.white),
            controller: scroll,
            tabs: [TitleTab('About', (_) => const [SliverToBoxAdapter(child: SizedBox(height: 3000))])],
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();

    /// How light each row at the page's right edge is.
    Future<List<double>> edge() async => (await t.runAsync(() async {
          final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final bytes = (await image.toByteData())!, width = image.width, height = image.height;
          image.dispose();
          return [for (var y = 0; y < height; y++) bytes.getUint8((y * width + width - 3) * 4) / 255];
        }))!;
    double step(List<double> rows) => [for (var y = 1; y < rows.length; y++) (rows[y] - rows[y - 1]).abs()].reduce(math.max);
    int end(List<double> rows) => rows.lastIndexWhere((v) => v > .3);

    final rest = await edge();
    expect(step(rest), lessThan(.05));
    final finger = await t.startGesture(const Offset(195, 300));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(0, 20));
      await t.pump();
    }
    final by = -scroll.offset;
    expect(by, greaterThan(80), reason: 'the page is pulled past its top');
    final pulled = await edge();
    expect(step(pulled), lessThan(.05), reason: 'the cover is cut off');
    expect(end(pulled) - end(rest), greaterThan(by * .6), reason: 'the cover grows with the page');
    await finger.up();
    await t.pumpAndSettle();
    expect(await edge(), rest);
  });

  for (final (name, alt) in [('Moonlit Garden', ''), ('Moonlit Garden', 'Garden of the Moon'), ('The Long Tale of the Moonlit Garden and Those Who Keep It', '')]) {
    testWidgets('the bar shows the name only once the large one is gone: $name, ${alt.isEmpty ? 'alone' : 'with another name'}', (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await t.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.dark, platform: TargetPlatform.iOS),
        home: Scaffold(
          body: TitlePage(
            title: name,
            altTitle: alt,
            look: CoverLook.poster,
            cover: (context, box, fit, {blurred = false}) => const ColoredBox(color: Colors.white),
            controller: scroll,
            tabs: [
              TitleTab('About', (_) => const [SliverToBoxAdapter(child: SizedBox(height: 3000))]),
              TitleTab('Similar', (_) => const []),
            ],
          ),
        ),
      ));
      await t.pumpAndSettle();
      final large = find.descendant(of: find.byType(FoldTitle), matching: find.text(name));
      final small = find.byWidgetPredicate((w) => w is Text && w.data == name && w.maxLines == 1);
      final startsAt = t.getBottomLeft(large).dy;
      var shown = 0.0;
      for (var at = 0.0; at < startsAt + 80; at += 4) {
        scroll.jumpTo(at);
        await t.pump();
        if (small.evaluate().isEmpty) continue;
        shown = t.widget<Opacity>(find.ancestor(of: small, matching: find.byType(Opacity)).first).opacity;
        // The buttons end 48 px down.
        if (shown > 0) expect(startsAt - at, lessThan(48), reason: 'both names at once, $at px down');
      }
      expect(shown, 1, reason: 'the name is in the bar by then');
    });
  }

  testWidgets('on a wide window, the cover scrolled up goes out below the bar, not over it, and is whole until then', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 500));
    debugDisableShadows = false;
    final cover = redCover(), key = GlobalKey();
    await t.pumpWidget(RepaintBoundary(
        key: key, child: page(cover, brightness: Brightness.light, tags: const SizedBox(height: 900), tabs: [TitleTab('Chapters', (_) => const [SliverToBoxAdapter(child: SizedBox(height: 40))]), TitleTab('About', aside: true, (_) => const [])])));
    await colours(t);
    final at = t.getRect(find.byWidgetPredicate((w) => w is ClipRRect && w.borderRadius == BorderRadius.circular(Radii.md)).first);
    Future<List<int>> line(double y) async => (await t.runAsync(() async {
          final b = (await (await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage()).toByteData())!;
          return [for (var x = at.left.round() + 20; x < at.right - 20; x += 10) b.getUint8((y.round() * 1400 + x) * 4)];
        }))!;
    final before = await line(kToolbarHeight / 2);
    expect(await line(at.top + 1), everyElement(greaterThan(190)), reason: 'nothing of it is faded at rest');
    await t.sendEventToBinding(PointerScrollEvent(position: at.center, kind: PointerDeviceKind.mouse, scrollDelta: const Offset(0, 90)));
    await t.pumpAndSettle();
    final beside = (await t.runAsync(() async {
      final b = (await (await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage()).toByteData())!;
      return [for (var y = kToolbarHeight.round() - 3; y < kToolbarHeight + 30; y++) b.getUint8((y * 1400 + at.left.round() - 4) * 4 + 2)];
    }))!;
    expect([for (var i = 1; i < beside.length; i++) (beside[i] - beside[i - 1]).abs()], everyElement(lessThan(6)), reason: 'its shadow fades out with it: $beside');
    expect(await line(kToolbarHeight / 2), before);
    expect(await line(kToolbarHeight + 40), everyElement(greaterThan(190)), reason: 'it did scroll');
    debugDisableShadows = true;
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('in the iOS style the page fades out under its buttons and tabs, with no edge and no jump', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    final scroll = ScrollController(), shot = GlobalKey();
    addTearDown(scroll.dispose);
    // White from side to side, also behind the tabs: whatever darkens it is the page's own.
    Widget white(double height, {double above = 0}) => SizedBox(height: height, child: CustomPaint(size: Size.infinite, painter: _White(above)));
    await t.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        theme: ThemeData(brightness: Brightness.dark, platform: TargetPlatform.iOS),
        home: Scaffold(
          body: TitlePage(title: 'Moonlit Garden', controller: scroll, buttons: white(900), tabs: [
            TitleTab('About', (_) => [SliverToBoxAdapter(child: white(3000, above: 120))]),
            TitleTab('Similar', (_) => const []),
          ]),
        ),
      ),
    ));
    await t.pumpAndSettle();
    scroll.jumpTo(700);
    await t.pump();
    final tabs = find.text('Similar');
    for (var at = 700.0; t.getCenter(tabs).dy > 260; at += 40) {
      scroll.jumpTo(at);
      await t.pump();
    }

    /// How light each row at the page's left edge is, from the top to under the tabs.
    Future<List<double>> edge() async => (await t.runAsync(() async {
          final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final bytes = (await image.toByteData())!, width = image.width;
          image.dispose();
          return [for (var y = 0; y < 200; y++) bytes.getUint8((y * width + 2) * 4) / 255];
        }))!;

    var before = await edge();
    expect(before.first, lessThan(.15));
    expect(before.last, 1);
    var rows = 0.0, steps = 0.0;
    for (var i = 0; i < 110; i++) {
      scroll.jumpTo(scroll.offset + 2);
      await t.pump();
      final now = await edge();
      for (var y = 1; y < now.length; y++) {
        rows = math.max(rows, (now[y] - now[y - 1]).abs());
        steps = math.max(steps, (now[y] - before[y]).abs());
      }
      before = now;
    }
    expect(t.getCenter(tabs).dy, lessThan(110), reason: 'the tabs came to rest under the buttons');
    expect(rows, lessThan(.08), reason: 'an edge');
    expect(steps, lessThan(.15), reason: 'a jump');
  });
}

class _White extends CustomPainter {
  const _White(this.above);
  final double above;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Rect.fromLTRB(-20, -above, size.width + 20, size.height), Paint()..color = Colors.white);
  @override
  bool shouldRepaint(_White old) => false;
}
