import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show OffsetLayer, RenderFlow, RenderSliverPersistentHeader;
import 'package:flutter/services.dart' show SystemChrome;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/cover_behind.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/library_top.dart';
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' as l;
import 'library_swipe_cost_test.dart' as cost;

void main() {
  final covers = find.descendant(of: find.byType(LibraryTop), matching: find.byType(PageView));

  /// [n] series being read (Book n the last one), and enough others to scroll.
  Future<void> open(WidgetTester t, int n, {String layout = 'touch', Size size = const Size(412, 915), String style = 'material', int others = 30}) async {
    await l.start(t, layout: layout, size: size, style: style);
    app.settings.set('theme.mode', 'dark');
    for (var i = 1; i <= n; i++) {
      final s = l.series('b$i', 'Book $i', chapters: 5);
      app.shelf.add(s);
      app.history.record(s.chapterOf(s.chapters[1]), 2);
      app.history.lastIn(s.key)!.at = DateTime(2026, 1, i);
    }
    for (var i = 0; i < others; i++) {
      app.shelf.add(l.single('x$i', 'Other $i'));
    }
    await t.pumpWidget(const ReaderApp());
    nav.go('library');
    await t.pumpAndSettle();
  }

  /// The book named under the covers or in the slim line.
  String now(WidgetTester t) => t
      .elementList(find.descendant(of: find.byType(LibraryTop), matching: find.byType(Text)))
      .where((e) => e.findAncestorWidgetOfExactType<GalleryCard>() == null)
      .map((e) => (e.widget as Text).data ?? '')
      .firstWhere((x) => x.startsWith('Book '), orElse: () => '');

  testWidgets("the phone's clock and icons stand out on every section, with and without a cover behind", (t) async {
    for (final n in [0, 3]) {
      await open(t, n, others: 0);
      for (final (mode, icons, page) in [('light', Brightness.dark, Brightness.light), ('dark', Brightness.light, Brightness.dark)]) {
        app.settings.set('theme.mode', mode);
        for (final section in ['library', 'updates', 'history', 'downloads', 'settings', 'library']) {
          nav.go(section);
          await t.pumpAndSettle();
          final style = SystemChrome.latestStyle!;
          expect((style.statusBarIconBrightness, style.statusBarBrightness), (icons, page), reason: '$section, $mode, $n read');
        }
      }
      await t.pumpWidget(const SizedBox());
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('a window made narrower or wider keeps the big covers apart, on the same book', (t) async {
    await open(t, 5, size: const Size(1280, 800));
    await t.fling(covers, const Offset(-300, 0), 1000);
    await t.pumpAndSettle();
    expect(now(t), 'Book 4');
    for (final width in [834.0, 1280.0]) {
      t.view.physicalSize = Size(width, 800) * t.view.devicePixelRatio;
      await t.pumpAndSettle();
      expect(now(t), 'Book 4');
      final at = [for (final e in find.descendant(of: covers, matching: find.byType(GalleryCover)).evaluate()) t.getRect(find.byWidget(e.widget))]
        ..sort((a, b) => a.left.compareTo(b.left));
      expect(at.length, greaterThanOrEqualTo(3));
      for (var i = 1; i < at.length; i++) {
        expect(at[i].left, greaterThan(at[i - 1].right), reason: '$width wide');
      }
    }
  });

  testWidgets('a big cover’s menu takes it off, and Undo brings it back', (t) async {
    await open(t, 3);
    Finder cover(int n) => find.descendant(of: find.byType(LibraryTop), matching: find.byWidgetPredicate((w) => w is GalleryCover && w.g.title == 'Book $n'));
    expect(now(t), 'Book 3');
    await t.longPressAt(t.getCenter(covers));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Not reading now'));
    await t.pumpAndSettle();
    await t.tap(find.text('Not reading now'));
    await t.pumpAndSettle();
    expect(now(t), 'Book 2');
    expect(cover(3), findsNothing);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(cover(3), findsWidgets);
  });

  testWidgets('swiping the big covers moves through the books and round again; swiping the grid changes category', (t) async {
    await open(t, 3);
    final other = app.shelf.addCategory('Other');
    await t.pumpAndSettle();
    expect(now(t), 'Book 3');
    expect(find.text('Chapter 2, page 3 of 4'), findsOneWidget);
    for (final next in ['Book 2', 'Book 1', 'Book 3']) {
      await t.fling(covers, const Offset(-200, 0), 1000);
      await t.pumpAndSettle();
      expect(now(t), next);
      expect(nav.libraryTab.value, app.shelf.all.id);
    }
    await t.fling(covers, const Offset(200, 0), 1000);
    await t.pumpAndSettle();
    expect(now(t), 'Book 1');

    await t.flingFrom(t.getCenter(find.byType(GalleryCard).hitTestable().first), const Offset(-250, 0), 1000);
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, other.id);
    expect(covers, findsNothing, reason: 'nothing is being read in it');
    expect(t.takeException(), isNull);
  });

  for (final n in [0, 1, 2]) {
    testWidgets('$n books being read', (t) async {
      await open(t, n);
      expect(covers, n == 0 ? findsNothing : findsOneWidget);
      expect(find.byTooltip('Continue'), n == 0 ? findsNothing : findsOneWidget);
      if (n == 0) return;
      await t.fling(covers, const Offset(200, 0), 1000);
      await t.pumpAndSettle();
      expect(now(t), 'Book $n', reason: 'nothing before the first');
      await t.fling(covers, const Offset(-200, 0), 1000);
      await t.pumpAndSettle();
      expect(now(t), 'Book 1');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a tap on the middle cover opens its title, one on the side brings it to the middle', (t) async {
    await open(t, 3);
    final box = t.getRect(covers);
    await t.tapAt(Offset(box.right - 8, box.center.dy));
    await t.pumpAndSettle();
    expect(now(t), 'Book 2');
    expect(find.byType(DetailScreen), findsNothing);
    await t.tapAt(box.center);
    await t.pumpAndSettle();
    expect(t.widget<DetailScreen>(find.byType(DetailScreen)).gallery.title, 'Book 2');
  });

  testWidgets('the slim line follows the scroll and stays under the bar', (t) async {
    await open(t, 3);
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    final play = find.byTooltip('Continue').hitTestable();
    final top = t.getRect(find.byType(GalleryGrid)).top;
    final start = t.getCenter(play).dy;
    list.jumpTo(100);
    await t.pump();
    expect(t.getCenter(play).dy, closeTo(start - 100, 2), reason: 'it moves with the page');
    list.jumpTo(900);
    await t.pump();
    expect(play, findsOneWidget);
    expect(t.getCenter(play).dy, inInclusiveRange(top, top + 60));
    expect(now(t), 'Book 3');
    list.jumpTo(0);
    await t.pump();
    expect(t.getCenter(play).dy, start);
  });

  ScrollPosition list(WidgetTester t) => Scrollable.of(t.element(find.byType(PaneHeader, skipOffstage: false))).position;
  final bigCover = find.descendant(of: covers, matching: find.byType(GalleryCover)).first;

  /// Whether the slim line is all that's left.
  bool slim(WidgetTester t) {
    final top = t.renderObject<RenderSliverPersistentHeader>(find.byType(SliverPersistentHeader, skipOffstage: false));
    return top.geometry!.paintExtent < top.minExtent + .5;
  }

  for (final (style, size) in const [('material', Size(412, 915)), ('ios', Size(390, 844)), ('material', Size(834, 1194))]) {
    testWidgets('however few titles there are, a page that scrolls gets to the slim line ($style, ${size.width.toInt()})', (t) async {
      var scrolled = 0;
      for (final others in [0, 2, 3, 6, 9, 12, 20]) {
        await open(t, 1, others: others, size: size, style: style);
        final at = list(t);
        if (at.maxScrollExtent > 0) {
          scrolled++;
          at.jumpTo(at.maxScrollExtent);
          await t.pump();
          expect(slim(t), isTrue, reason: 'with $others others');
        }
        await t.pumpWidget(const SizedBox());
      }
      expect(scrolled, greaterThan(2));
    });
  }

  testWidgets('on a short page the bar folds once and comes back once, however fast the swipe', (t) async {
    await open(t, 3, others: 1);
    t.view.devicePixelRatio = 3.25;
    t.view.physicalSize = const Size(1220, 2712);
    t.view.padding = const FakeViewPadding(top: 130, bottom: 52);
    t.view.viewPadding = const FakeViewPadding(top: 130, bottom: 52);
    await t.pumpAndSettle();
    final bar = find.descendant(of: find.byType(HidingBar), matching: find.byType(ClipRect)).first;
    final pos = t.stateList<ScrollableState>(find.byType(Scrollable)).map((s) => s.position).firstWhere((p) => p.axis == Axis.vertical && p.maxScrollExtent > 0);
    for (var speed = 1000.0; speed <= 6000; speed += 100) {
      final heights = [t.getSize(bar).height];
      await t.timedDragFrom(const Offset(180, 600), Offset(0, -speed * .06), const Duration(milliseconds: 60), frequency: 120);
      for (var i = 0; i < 120; i++) {
        await t.pump(const Duration(microseconds: 8333));
        heights.add(t.getSize(bar).height);
      }
      final moves = [for (var i = 1; i < heights.length; i++) if (heights[i] != heights[i - 1]) heights[i] > heights[i - 1]];
      final turns = [for (var i = 1; i < moves.length; i++) if (moves[i] != moves[i - 1]) moves[i]];
      expect(turns.length, lessThanOrEqualTo(1), reason: '$speed px/s: $heights');
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 0, reason: '$speed px/s');
      pos.jumpTo(0);
      await t.pumpAndSettle();
    }
  });

  testWidgets('a page with all its titles on screen still does not scroll', (t) async {
    await open(t, 1, others: 1);
    expect(list(t).maxScrollExtent, 0);
  });

  testWidgets('a category with plenty of titles ends right after them', (t) async {
    await open(t, 1);
    list(t).jumpTo(list(t).maxScrollExtent);
    await t.pump();
    final bar = t.getRect(find.byType(HidingBar)).top;
    expect(bar - t.getRect(find.byType(GalleryCard).last).bottom, inInclusiveRange(0, 24));
  });

  /// Drags the page up by [by], slowly, and lets go.
  Future<void> dragUp(WidgetTester t, double by) async {
    final g = await t.startGesture(const Offset(300, 700));
    for (var i = 0; i < 20; i++) {
      await g.moveBy(Offset(0, -by / 20));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pump(const Duration(milliseconds: 500));
    await g.up();
  }

  for (final style in ['material', 'ios']) {
    testWidgets('let go halfway, the covers go to the nearer end; held, they stay with the finger ($style)', (t) async {
      await open(t, 1, style: style);
      app.settings.set('theme.motion', 'on');
      await t.pumpAndSettle();
      final whole = t.getRect(bigCover).height;
      await dragUp(t, 140);
      final let = t.getRect(bigCover).height;
      expect(let, lessThan(whole - 20), reason: 'it followed the finger');
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(t.getRect(bigCover).height, inExclusiveRange(let, whole), reason: 'it moves there');
      await t.pumpAndSettle();
      expect(t.getRect(bigCover).height, closeTo(whole, 1));

      await dragUp(t, 360);
      expect(slim(t), isFalse);
      await t.pumpAndSettle();
      expect(slim(t), isTrue);
      final line = list(t).pixels;
      await dragUp(t, 200);
      await t.pumpAndSettle();
      expect(list(t).pixels, greaterThan(line + 150), reason: 'past them the page stops anywhere');
    });
  }

  testWidgets('a tap that stops the covers on their way does not leave them halfway', (t) async {
    await open(t, 1);
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    await dragUp(t, 360);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final g = await t.startGesture(const Offset(300, 700));
    await t.pump(const Duration(milliseconds: 100));
    expect(slim(t), isFalse);
    await g.cancel();
    await t.pumpAndSettle();
    expect(slim(t), isTrue);
  });

  testWidgets('without animations they are at the nearer end at once', (t) async {
    await open(t, 1);
    app.settings.set('theme.motion', 'off');
    await t.pumpAndSettle();
    await dragUp(t, 360);
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    expect(slim(t), isTrue);
  });

  testWidgets('a mouse wheel is never pulled back', (t) async {
    await open(t, 1);
    await dragUp(t, 60);
    await t.pumpAndSettle();
    final from = list(t).pixels, mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(const Offset(300, 700));
    for (var i = 1; i <= 3; i++) {
      await t.sendEventToBinding(mouse.scroll(const Offset(0, 50)));
      await t.pumpAndSettle();
      expect(list(t).pixels, closeTo(from + 50 * i, .01));
    }
  });

  testWidgets('Settings › Library › Large covers open or close fully', (t) async {
    await open(t, 1);
    app.settings.set('lib.settle', false);
    await t.pumpAndSettle();
    await dragUp(t, 200);
    final let = list(t).pixels;
    await t.pumpAndSettle();
    expect(list(t).pixels, let);
  });

  testWidgets('the middle cover is behind the page, from the top of the screen, and gone with the covers', (t) async {
    await open(t, 3);
    final behind = find.descendant(of: find.byType(CoverBehind), matching: find.byType(GalleryCover));
    String title() => t.widget<GalleryCover>(behind).g.title;
    Rect at() => t.getRect(find.descendant(of: find.byType(CoverBehind), matching: find.byType(CoverLayers)));
    expect(title(), 'Book 3');
    expect(at().top, 0);
    expect(at().bottom, closeTo(t.getRect(covers).bottom, 1));
    final whole = at().height;
    list(t).jumpTo(150);
    await t.pump();
    expect(at().height, whole, reason: 'squashed');
    expect(at().top, closeTo(-150, .1), reason: 'it goes up with the page');
    list(t).jumpTo(0);
    await t.pump();

    await t.fling(covers, const Offset(-300, 0), 1000);
    await t.pumpAndSettle();
    expect(title(), 'Book 2');
    app.settings.set('lib.behind', false);
    await t.pumpAndSettle();
    expect(t.widget<AnimatedOpacity>(find.descendant(of: find.byType(CoverBehind), matching: find.byType(AnimatedOpacity))).opacity, 0);
    expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Glow'), findsOneWidget);
  });

  testWidgets('in the iOS style nothing fades under the bar until titles pass there', (t) async {
    await open(t, 3, style: 'ios', size: const Size(390, 844));
    double fade() => t.widget<AnimatedOpacity>(find.descendant(of: find.byType(EdgeFade), matching: find.byType(AnimatedOpacity)).last).opacity;
    list(t).jumpTo(150);
    await t.pumpAndSettle();
    expect(fade(), 0);
    list(t).jumpTo(900);
    await t.pumpAndSettle();
    expect(fade(), 1);
  });

  testWidgets('scrolling leaves no edge in the colour behind the covers', (t) async {
    await open(t, 1);
    app.settings.set('lib.behind', false);
    await t.pumpAndSettle();
    final at = list(t);
    for (final px in [100.0, 200.0, 300.0]) {
      at.jumpTo(px);
      await t.pump();
      final glow = t.getRect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Glow'));
      final top = t.getRect(find.byType(GalleryGrid)).top;
      expect(glow.top, closeTo(top, 1), reason: 'at $px it starts, see-through, under the bar');
      expect(glow.bottom, greaterThan(top + 40));
    }
  });

  testWidgets('the book read last comes to the middle', (t) async {
    await open(t, 3);
    await t.fling(covers, const Offset(-200, 0), 1000);
    await t.pumpAndSettle();
    expect(now(t), 'Book 2');
    final s = l.series('b1', 'Book 1', chapters: 5);
    app.history.record(s.chapterOf(s.chapters[3]), 1);
    await t.pumpAndSettle();
    expect(now(t), 'Book 1');
    expect(find.text('Chapter 4, page 2 of 4'), findsOneWidget);
  });

  testWidgets('a phone on its side has the slim line, so its grid shows', (t) async {
    await open(t, 3, size: const Size(915, 412));
    expect(covers, findsNothing);
    expect(now(t), 'Book 3');
    expect(find.byType(GalleryCard).hitTestable(), findsWidgets);
  });

  testWidgets('Settings › Library › Books you’re reading', (t) async {
    await open(t, 3);
    app.settings.set('lib.reading', 'line');
    await t.pumpAndSettle();
    expect(covers, findsNothing);
    expect(now(t), 'Book 3');
    app.settings.set('lib.reading', 'off');
    await t.pumpAndSettle();
    expect(find.byTooltip('Continue'), findsNothing);
  });

  testWidgets('searching puts them away', (t) async {
    await open(t, 3);
    await t.tap(find.byTooltip('Search the library'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Book 1');
    await t.pumpAndSettle();
    expect(find.byTooltip('Continue'), findsNothing);
    expect([for (final c in t.widgetList<GalleryCard>(find.byType(GalleryCard))) c.gallery.title], ['Book 1']);
  });

  testWidgets('a book the user blurs is blurred and unnamed there too, until tapped', (t) async {
    await open(t, 1);
    app.settings.set('bl.library', true);
    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Book 1', action: BlAction.blur)];
    await t.pumpAndSettle();
    expect(now(t), '');
    expect(find.descendant(of: find.byType(LibraryTop), matching: find.text('Blurred by your filters')), findsWidgets);
    await t.tapAt(t.getCenter(covers));
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing);
    expect(now(t), 'Book 1');
  });

  for (final (layout, size, columns) in const [
    ('touch', Size(412, 915), 3),
    ('touch', Size(834, 1194), 4),
    ('touch', Size(1194, 834), 6),
    ('touch', Size(1280, 800), 7),
    ('desktop', Size(1400, 860), 4),
  ]) {
    testWidgets('$columns covers across at ${size.width.toInt()} ($layout), and the user\'s own size stays', (t) async {
      await open(t, 0, layout: layout, size: size);
      int across() {
        final tops = [for (final e in find.byType(GalleryCard).hitTestable().evaluate()) t.getTopLeft(find.byWidget(e.widget)).dy];
        return tops.where((y) => y == tops.first).length;
      }

      expect(across(), columns);
      app.settings.set('grid.width', 300.0);
      await t.pumpAndSettle();
      expect(across(), layout == 'desktop' ? 2 : (size.width / 300).round());
      app.settings.set('grid.width', null);
      await t.pumpAndSettle();
      expect(across(), columns);
    });
  }

  testWidgets('a card says how much is left', (t) async {
    await open(t, 1);
    app.shelf.categoryChanged(app.shelf.all..sort = 'title');
    await t.pumpAndSettle();
    expect(find.descendant(of: find.byType(GalleryCard), matching: find.text('5 chapters')), findsOneWidget);
    final s = l.series('b1', 'Book 1', chapters: 5);
    app.history.markRead([for (final c in s.chapters.take(2)) s.chapterOf(c)]);
    await t.pumpAndSettle();
    final card = find.ancestor(of: find.text('3 left'), matching: find.byType(GalleryCard));
    expect(card, findsOneWidget);
  });

  testWidgets('scrolling shrinks the middle cover into the line, without building or laying out the page', (t) async {
    await open(t, 3);
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    final middle = find.descendant(of: covers, matching: find.byWidgetPredicate((w) => w is GalleryCover && w.g.title == 'Book 3')).first;
    Rect at(double px) {
      list.jumpTo(px);
      return Rect.zero;
    }

    final sizes = <double>[t.getRect(middle).height];
    for (final px in [100.0, 200.0, 300.0]) {
      at(px);
      await t.pump();
      final r = t.getRect(middle), name = t.getRect(find.text('Book 3').first);
      sizes.add(r.height);
      expect(r.bottom, lessThanOrEqualTo(name.top), reason: 'at $px the cover is over its name');
    }
    expect(sizes, [for (final x in [...sizes]..sort((a, b) => b.compareTo(a))) x], reason: 'it only shrinks');
    expect(sizes.last, lessThan(sizes.first / 2));

    final scroll = await cost.measure(t, () async {
      for (var i = 0; i < 6; i++) {
        at(300.0 - i * 20);
        await t.pump();
      }
    });
    expect(scroll.builds, lessThan(6 * 25), reason: 'scrolling rebuilt what it only moves');
    expect(scroll.layouts['RenderParagraph'], isNull, reason: 'scrolling laid the words out again');
  });

  for (final (size, text) in const [(Size(412, 915), 1.0), (Size(360, 640), 1.0), (Size(412, 915), 1.6), (Size(834, 1194), 1.0), (Size(1280, 800), 1.0)]) {
    testWidgets('at ${size.width.toInt()}, text $text: the title goes straight to its place in the line, without a jump', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t, 3, size: size);
      final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
      final cover = find.descendant(of: covers, matching: find.byWidgetPredicate((w) => w is GalleryCover && w.g.title == 'Book 3')).first;
      // Takes the large one's place at the end.
      final small = find.descendant(of: find.byType(LibraryTop), matching: find.byWidgetPredicate((w) => w is GalleryCover && w.width == 32));
      final seen = <({double px, Rect cover, Rect name, Rect button})>[];
      for (var px = 0.0; ; px += 3) {
        list.jumpTo(px);
        await t.pump();
        final name = t.getRect(find.text('Book 3').first), large = t.getRect(cover);
        if (px > 100 && name == seen.last.name) break;
        final gone = seen.isNotEmpty && large.height > seen.last.cover.height + 20;
        seen.add((px: px, cover: gone ? t.getRect(small) : large, name: name, button: t.getRect(find.byIcon(Icons.play_arrow_rounded).first)));
      }
      expect(seen.length, greaterThan(80));
      final end = seen.last;
      expect(end.name.center.dy, inInclusiveRange(end.cover.top, end.cover.bottom));
      expect(end.name.left, greaterThan(end.cover.right));
      final right = seen.first.name.left < end.name.left;
      int? shrinks;
      for (final (i, a) in seen.indexed) {
        expect(a.cover.deflate(.5).overlaps(a.name), isFalse, reason: 'at ${a.px}: ${a.cover} ${a.name}');
        expect(a.name.overlaps(a.button), isFalse, reason: 'at ${a.px}: ${a.name} ${a.button}');
        expect(a.name.top - a.cover.bottom, lessThan(size.width > 600 ? 60 : 40), reason: 'at ${a.px} the cover is on its own');
        if (right) expect(a.name.left, lessThanOrEqualTo(end.name.left + .01), reason: 'at ${a.px} it is past its place');
        if (i == 0) continue;
        final b = seen[i - 1];
        expect((a.name.left - b.name.left) * (right ? 1 : -1), greaterThan(-.01), reason: 'at ${a.px} it turned back');
        expect(a.cover.height, lessThanOrEqualTo(b.cover.height + .01), reason: 'at ${a.px} the cover grew');
        // The page scrolls a little before the header is at the top and starts to shrink.
        if (shrinks == null && a.cover.height < b.cover.height - .5) shrinks = i;
        if (shrinks == null || i < shrinks + 3 || i > seen.length - 3) continue;
        final c = seen[i - 2];
        double change(double Function(Rect cover, Rect name) of) => ((of(a.cover, a.name) - of(b.cover, b.name)) - (of(b.cover, b.name) - of(c.cover, c.name))).abs();
        expect(change((cover, _) => cover.height), lessThan(.5), reason: 'at ${a.px} the cover changed speed');
        expect(change((_, name) => name.left), lessThan(.5), reason: 'at ${a.px} the title changed speed sideways');
        expect(change((_, name) => name.center.dy), lessThan(.5), reason: 'at ${a.px} the title changed speed');
      }
    });
  }

  testWidgets('scrolled down, a long title and its chapter only get smaller, in height and in width', (t) async {
    for (final name in ['Book', 'Book 3 and the academy', 'Book 3 and the regressed mercenary who has a plan for everyone']) {
      await open(t, 0);
      final s = l.series('long', name, chapters: 5);
      app.shelf.add(s);
      app.history.record(s.chapterOf(s.chapters[1]), 2);
      await t.pumpAndSettle();
      final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
      Finder top(String text) => find.descendant(of: find.byWidgetPredicate((w) => w is Flow), matching: find.text(text));
      expect(top(name), findsOneWidget);
      Rect? last;
      for (final (text, line) in [(name, 'title'), ('Chapter 2, page 3 of 4', 'chapter')]) {
        final sizes = <Size>[];
        for (var px = 0.0; px < 520; px += 4) {
          list.jumpTo(px);
          await t.pump();
          last = t.getRect(top(text));
          // What's cut off isn't seen.
          final box = t.renderObject<RenderBox>(top(text));
          for (RenderObject child = box; child.parent is! RenderFlow; child = child.parent!) {
            final clip = child.parent!.describeApproximatePaintClip(child);
            if (clip != null) last = last!.intersect(MatrixUtils.transformRect(child.parent!.getTransformTo(null), clip));
          }
          expect(last!.overlaps(t.getRect(find.byTooltip('Continue'))), isFalse, reason: '$name, $line at $px');
          sizes.add(last.size);
        }
        expect(sizes.last.height, lessThan(sizes.first.height));
        for (var i = 1; i < sizes.length; i++) {
          expect(sizes[i].width, lessThanOrEqualTo(sizes[i - 1].width + .01), reason: '$name, $line wider at ${i * 4}');
          expect(sizes[i].height, lessThanOrEqualTo(sizes[i - 1].height + .01), reason: '$name, $line taller at ${i * 4}');
        }
        list.jumpTo(0);
        await t.pump();
      }
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a long title is not drawn between its end and the button, nor past it', (t) async {
    await open(t, 0);
    final s = l.series('long', 'Book 3 and the regressed mercenary who has a plan for everyone', chapters: 5);
    app.shelf.add(s);
    app.history.record(s.chapterOf(s.chapters[1]), 2);
    await t.pumpAndSettle();
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
    for (final px in [0.0, 150.0, 300.0, 380.0, 520.0]) {
      list.jumpTo(px);
      await t.pump();
      final title = t.getRect(find.descendant(of: find.byWidgetPredicate((w) => w is Flow), matching: find.text(s.title))), button = t.getRect(find.byTooltip('Continue'));
      for (final x in [button.left - 5, button.right + 1]) {
        late final int brightest;
        final strip = Rect.fromLTWH(x, title.top, 3, title.height);
        await t.runAsync(() async {
          final ratio = t.view.devicePixelRatio;
          final image = await layer.toImage(Rect.fromLTRB(strip.left * ratio, strip.top * ratio, strip.right * ratio, strip.bottom * ratio));
          final bytes = (await image.toByteData())!.buffer.asUint8List();
          image.dispose();
          brightest = [for (var i = 0; i < bytes.length; i += 4) bytes[i + 1]].reduce((a, b) => a > b ? a : b);
        });
        expect(brightest, lessThan(110), reason: 'at $px, x $x');
      }
    }
  });

  testWidgets('scrolled slowly, the letters shrink smoothly, not a whole pixel at a time', (t) async {
    await open(t, 0);
    t.view
      ..physicalSize = const Size(412, 915) * 3
      ..devicePixelRatio = 3;
    // The test font's letters are solid blocks, so their size is read off the picture.
    final s = l.series('long', 'EEEE', chapters: 5);
    app.shelf.add(s);
    app.history.record(s.chapterOf(s.chapters[1]), 2);
    await t.pumpAndSettle();
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
    final title = find.descendant(of: find.byWidgetPredicate((w) => w is Flow), matching: find.text('EEEE'));
    Future<Size> drawn() async {
      final r = t.getRect(title).inflate(4), ratio = t.view.devicePixelRatio;
      late Size size;
      await t.runAsync(() async {
        final image = await layer.toImage(Rect.fromLTRB(r.left * ratio, r.top * ratio, r.right * ratio, r.bottom * ratio));
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        final w = image.width, h = image.height;
        image.dispose();
        final greens = [for (var i = 1; i < bytes.length; i += 4) bytes[i]], dark = greens.reduce(math.min), light = greens.reduce(math.max);
        double at(int x, int y) => (greens[y * w + x] - dark) / (light - dark);
        // How much ink there is across the middle of the word and down the middle of its first letter.
        double most(Iterable<double> v) => v.reduce(math.max);
        size = Size(most([for (var y = 0; y < h; y++) [for (var x = 0; x < w; x++) at(x, y)].fold(0.0, (a, b) => a + b)]),
            most([for (var x = 0; x < w ~/ 4; x++) [for (var y = 0; y < h; y++) at(x, y)].fold(0.0, (a, b) => a + b)]));
      });
      return size;
    }

    final heights = <double>[], sizes = <double>[];
    for (var px = 20.0; px < 350; px += 2.3) {
      list.jumpTo(px);
      await t.pump();
      heights.add((await drawn()).height);
      sizes.add(t.getRect(title).height);
    }
    expect(heights.last, lessThan(heights.first * .8));
    final steps = [for (var i = 1; i < heights.length; i++) heights[i - 1] - heights[i]];
    // How much more a step took off the letters than off the line they're in.
    final jumps = [for (final (i, step) in steps.indexed) step - (sizes[i] - sizes[i + 1]) * heights[i] / sizes[i]];
    expect(jumps.reduce(math.max), lessThan(.6), reason: 'in pixels: $heights');
    expect(steps.reduce(math.min), greaterThan(-.3), reason: 'in pixels: $heights');
  });

  testWidgets('a long title is drawn to its end all the way, wherever it is', (t) async {
    await open(t, 0);
    final s = l.series('long', 'Book 3 and us', chapters: 5);
    app.shelf.add(s);
    app.history.record(s.chapterOf(s.chapters[1]), 2);
    await t.pumpAndSettle();
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
    var seen = 0;
    for (var px = 100.0; px < 460; px += 10) {
      list.jumpTo(px);
      await t.pump();
      final title = t.getRect(find.descendant(of: find.byWidgetPredicate((w) => w is Flow), matching: find.text(s.title)));
      if (title.right > t.getRect(find.byTooltip('Continue')).left - 12) continue;
      seen++;
      late final int brightest;
      await t.runAsync(() async {
        final ratio = t.view.devicePixelRatio;
        final image = await layer.toImage(Rect.fromLTRB((title.right - 6) * ratio, title.top * ratio, (title.right - 2) * ratio, title.bottom * ratio));
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        brightest = [for (var i = 1; i < bytes.length; i += 4) bytes[i]].reduce(math.max);
      });
      expect(brightest, greaterThan(150), reason: 'its last letter is missing at $px: $title');
    }
    expect(seen, greaterThan(5));
  });

  testWidgets('opening the search slides the covers away and closing it brings them back', (t) async {
    await open(t, 3);
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    await t.fling(covers, const Offset(-200, 0), 1000);
    await t.pumpAndSettle();
    expect(now(t), 'Book 2');
    double grid() => t.getTopLeft(find.byType(GalleryCard).first).dy;
    final down = grid();
    await t.tap(find.byTooltip('Search the library'));
    await t.pump();
    final tops = <double>[];
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 40));
      tops.add(grid());
    }
    expect(tops.toSet().length, greaterThan(4), reason: 'it moves there: $tops');
    expect(tops.first, lessThanOrEqualTo(down));
    await t.pumpAndSettle();
    expect(find.byTooltip('Continue'), findsNothing);
    final up = grid();
    expect(up, lessThan(down - 300));
    await t.enterText(find.byType(TextField), 'Book');
    await t.pumpAndSettle();
    expect(grid(), up, reason: 'typing moves nothing more');
    await t.enterText(find.byType(TextField), '');
    await t.tap(find.byTooltip('Close search').first);
    await t.pumpAndSettle();
    expect(grid(), down);
    expect(now(t), 'Book 2');
    final name = find.ancestor(of: find.text('Book 2').first, matching: find.byType(Opacity)).first;
    expect(t.widget<Opacity>(name).opacity, 1);
    await t.tapAt(t.getCenter(covers));
    await t.pumpAndSettle();
    expect(t.widget<DetailScreen>(find.byType(DetailScreen)).gallery.title, 'Book 2');
  });

  testWidgets('the search opened further down keeps the covers on screen where they are', (t) async {
    await open(t, 3);
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
    list.jumpTo(list.maxScrollExtent - 100);
    await t.pumpAndSettle();
    final card = find.byType(GalleryCard).hitTestable().last;
    final title = t.widget<GalleryCard>(card).gallery.title;
    final same = find.byWidgetPredicate((w) => w is GalleryCard && w.gallery.title == title);
    final before = t.getTopLeft(same).dy;
    await t.tap(find.byTooltip('Search the library'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Continue'), findsNothing);
    expect(t.getTopLeft(same).dy, closeTo(before, 1));
    await t.tap(find.byTooltip('Close search').first);
    await t.pumpAndSettle();
    expect(t.getTopLeft(same).dy, closeTo(before, 1));
  });

  testWidgets('the keyboard for a new category\'s name leaves the big covers as they are', (t) async {
    await open(t, 3);
    final box = t.getRect(covers);
    await t.ensureVisible(find.byTooltip('New category'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('New category'));
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 380);
    await t.pumpAndSettle();
    expect(covers, findsOneWidget);
    expect(t.getRect(covers), box);
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Later');
    await t.tap(find.widgetWithText(FilledButton, 'Create'));
    t.view.viewInsets = FakeViewPadding.zero;
    await t.pumpAndSettle();
    expect(app.shelf.categories.single.name, 'Later');
    expect(t.getRect(covers), box);
  });

  for (final (layout, size, style, left) in const [
    ('touch', Size(412, 915), 'material', 16.0),
    ('touch', Size(390, 844), 'ios', 18.0),
    ('touch', Size(834, 1194), 'material', 24.0),
    ('desktop', Size(640, 700), 'auto', 24.0),
  ]) {
    testWidgets('a pressed category lights up evenly around its name ($layout, $style, ${size.width.toInt()})', (t) async {
      await open(t, 1, layout: layout, size: size, style: style);
      app.shelf.addCategory('Manhwa');
      await t.pumpAndSettle();
      final line = find.byType(CategoryLine);
      for (final name in ['All', 'Manhwa']) {
        final word = find.descendant(of: line, matching: find.text(name)), text = t.getRect(word);
        final lit = t.getRect(find.ancestor(of: word, matching: find.byType(InkWell)).first);
        expect(text.left - lit.left, closeTo(lit.right - text.right, .5), reason: '$name: $text in $lit');
        expect(text.center.dy, closeTo(lit.center.dy, 1), reason: name);
        expect(text.left - lit.left, greaterThanOrEqualTo(8), reason: name);
        expect(lit.left, greaterThanOrEqualTo(t.getRect(line).left), reason: '$name is cut off');
      }
      final page = layout == 'desktop' ? t.getRect(find.byType(LibraryTop)).left : 0;
      expect(t.getRect(find.descendant(of: line, matching: find.text('All'))).left - page, closeTo(left, 2), reason: 'in line with the page');
    });
  }

  testWidgets('a tapped category slides in, also one further along', (t) async {
    await open(t, 2);
    for (final n in ['A', 'B']) {
      app.shelf.addCategory(n);
    }
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    await t.tap(find.text('B'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(find.text('Nothing in B yet'), findsOneWidget);
    final x = t.getCenter(find.text('Nothing in B yet')).dx;
    expect(x, greaterThan(206));
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, app.shelf.categories.last.id);
    expect(t.getCenter(find.text('Nothing in B yet')).dx, closeTo(206, 1));
    await t.ensureVisible(find.text('All'));
    await t.pumpAndSettle();
    await t.tap(find.text('All'));
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, app.shelf.all.id);
    expect(covers, findsOneWidget);
  });

  testWidgets('a phone picks how many covers go in a row', (t) async {
    await open(t, 0);
    int across() {
      final tops = [for (final e in find.byType(GalleryCard).hitTestable().evaluate()) t.getTopLeft(find.byWidget(e.widget)).dy];
      return tops.where((y) => y == tops.first).length;
    }

    await t.tap(find.byTooltip('Filter, sort and display'));
    await t.pumpAndSettle();
    await t.tap(find.text('Display'));
    await t.pumpAndSettle();
    for (final n in [2, 4, 3]) {
      await t.ensureVisible(find.text('$n'));
      await t.tap(find.text('$n'));
      await t.pumpAndSettle();
      expect(app.settings.isDefault('grid.width'), n == 3);
      expect(((412 - 20 + 10) / (coverWidth(t.element(find.byType(GalleryGrid))) + app.settings.d('grid.gap'))).round(), n);
    }
    app.settings.set('grid.width', null);
    await t.tapAt(const Offset(200, 40));
    await t.pumpAndSettle();
    expect(across(), 3);
  });
}
