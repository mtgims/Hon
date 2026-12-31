import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList, open, pages;
import 'touch_test.dart' show ChapterSource;
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

class _LongSeries extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 'long', title: 'Long', kind: 'series', tags: [
    for (var i = 0; i < 150; i++) Tag.parse('tag:tag $i'),
  ], chapters: [
    for (var i = 1; i <= 3000; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 4),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

// The iOS tab bar floats: pages go on under it, and each list ends clear of it.

double _top(BuildContext e) => (e.findRenderObject()! as RenderBox).localToGlobal(Offset.zero).dy;

double _bottom(BuildContext e) {
  final b = e.findRenderObject()! as RenderBox;
  return b.localToGlobal(Offset(0, b.size.height)).dy;
}

void main() {
  frostedTests();
  testWidgets('iPhone: pages run under the floating bar, and their ends scroll clear of it', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    t.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    app.settings.nav = ['home', 'library', 'downloads', 'history', 'blacklist', 'settings'];
    await t.runAsync(() async {
      for (var i = 0; i < 30; i++) {
        final d = await Directory(p.join(app.library.root(), 'Saved $i')).create(recursive: true);
        await File(p.join(d.path, '1.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
      }
      await app.library.scan();
    });
    for (var i = 0; i < 30; i++) {
      final g = Gallery(source: 'none', id: '$i', title: 'Item $i', pages: 3);
      app.downloads.tasks.add(DlTask(g, DlStatus.paused));
      app.history.record(g, 1);
    }
    app.settings.rules = [for (var i = 0; i < 30; i++) BlRule(pattern: 'tag $i')];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();

    final bar = find.byWidgetPredicate((w) => w is HidingBar);
    final hidden = <String>[];
    for (final page in pages) {
      await open(page);
      await t.pumpAndSettle();
      nav.showBars();
      await t.pumpAndSettle();
      expect(bar, findsOneWidget, reason: page);
      final pill = t.getRect(bar).top + 6;
      final pos = mainList(t);
      if (pos == null) continue;
      final list = (pos.context as ScrollableState).context;
      expect(_bottom(list), 844, reason: '$page goes on under the bar');
      // A lazy list only knows its true end once it has built its last rows.
      for (var i = 0; i < 5 && pos.pixels < pos.maxScrollExtent - .5 || i == 0; i++) {
        pos.jumpTo(pos.maxScrollExtent);
        await t.pumpAndSettle();
      }
      nav.showBars();
      await t.pumpAndSettle();
      var end = 0.0;
      void visit(Element e) {
        if (e.widget is RichText) end = end > _bottom(e) ? end : _bottom(e);
        e.visitChildren(visit);
      }
      list.visitChildElements(visit);
      if (end > pill) hidden.add('$page: text to $end, pill from $pill');
      expect(t.takeException(), isNull, reason: page);
    }
    expect(hidden, isEmpty);

    // A floating button sits over the bar, and comes down with it as it folds.
    await open('blacklist');
    await t.pumpAndSettle();
    mainList(t)!.jumpTo(0); // left at its end above, where the bar stays
    nav.showBars();
    await t.pumpAndSettle();
    final fab = find.widgetWithIcon(FloatingActionButton, Icons.add);
    expect(t.getRect(fab).bottom, lessThanOrEqualTo(t.getRect(bar).top + 6));
    final shown = t.getRect(fab).bottom;
    await t.dragFrom(const Offset(195, 500), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(t.getRect(fab).bottom, greaterThan(shown), reason: 'follows the bar down');
    expect(t.getRect(fab).bottom, lessThanOrEqualTo(844 - 34), reason: 'clear of the home indicator');
  });

  // The room under the list is fixed: following the floating buttons as the bar folds would lay
  // the whole list out again every frame.
  testWidgets("iPhone: a long series keeps its length while the bar folds, and its end clears the buttons", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    t.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    app.sources['ch'] = _LongSeries();
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_LongSeries.series)));
    await t.pumpAndSettle();
    await t.tap(find.text('About'));
    await t.pumpAndSettle();
    final pos = mainList(t)!;
    for (var last = -1.0; last != pos.maxScrollExtent;) {
      last = pos.maxScrollExtent;
      pos.jumpTo(last);
      await t.pumpAndSettle();
    }
    nav.showBars();
    await t.pumpAndSettle();
    final length = pos.maxScrollExtent;
    final lengths = <double>{};
    final g = await t.startGesture(const Offset(195, 500));
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(0, 12));
      await t.pump(const Duration(milliseconds: 16));
      lengths.add(pos.maxScrollExtent);
    }
    for (var i = 0; i < 24; i++) {
      await g.moveBy(const Offset(0, -12));
      await t.pump(const Duration(milliseconds: 16));
      lengths.add(pos.maxScrollExtent);
    }
    await g.up();
    await t.pumpAndSettle();
    expect(lengths, {length}, reason: 'the list kept its length while the bar folded');

    pos.jumpTo(pos.maxScrollExtent);
    nav.showBars();
    await t.pumpAndSettle();
    var end = 0.0;
    void visit(Element e) {
      if (e.widget is RichText) end = end > _bottom(e) ? end : _bottom(e);
      e.visitChildren(visit);
    }
    (pos.context as ScrollableState).context.visitChildElements(visit);
    final buttons = find.byWidgetPredicate((w) => w is Measured).evaluate().map((e) => _top(e)).reduce((a, b) => a < b ? a : b);
    expect(end, lessThanOrEqualTo(buttons), reason: 'the last chapter scrolls clear of the floating buttons');
  });

  testWidgets('the tab bar keeps its labels inside the pill at the largest text size', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    app.settings.set('theme.textScale', 1.8);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  // Building all of a long series' tags at once dropped frames on open.
  testWidgets("a series page opens with only the tags its first rows can hold built, and the rest on More", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    app.sources['ch'] = _LongSeries();
    await t.pumpWidget(MaterialApp(home: DetailScreen(_LongSeries.series)));
    await t.pumpAndSettle();
    await t.tap(find.text('About'));
    await t.pumpAndSettle();
    final chips = find.byType(TagChip, skipOffstage: false);
    expect(chips, findsWidgets);
    expect({for (final e in chips.evaluate()) t.getRect(find.byWidget(e.widget)).top}, hasLength(2), reason: 'two rows, as the setting says');
    expect(find.text('tag 149', skipOffstage: false), findsNothing);
    final more = find.descendant(of: find.byType(FoldLink), matching: find.byTooltip('More'));
    await t.ensureVisible(more);
    await t.pump();
    await t.tap(more);
    await t.pumpAndSettle();
    expect(chips, findsNWidgets(150));
    await t.pumpWidget(const SizedBox());
  });

  // Chips keep their own layer, like list rows, or the whole block repaints every frame.
  testWidgets('tag chips keep their painting while a series page scrolls', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'ios');
    app.sources['ch'] = _LongSeries();
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_LongSeries.series)));
    await t.pumpAndSettle();
    await t.tap(find.text('About'));
    await t.pumpAndSettle();
    final pos = mainList(t)!;
    for (var last = -1.0; last != pos.maxScrollExtent;) {
      last = pos.maxScrollExtent;
      pos.jumpTo(last);
      await t.pumpAndSettle();
    }
    final chips = find.byType(TagChip, skipOffstage: false);
    expect(chips, findsWidgets);
    for (final e in chips.evaluate()) {
      RenderObject? r = e.findRenderObject();
      while (r != null && !r.isRepaintBoundary) {
        r = r.parent;
      }
      expect((r! as RenderBox).size, (e.findRenderObject()! as RenderBox).size, reason: 'its own layer, not the whole page');
    }
  });
}

void frostedTests() {
  for (final (name, size, style, nav) in [
    ('Android', const Size(390, 844), 'material', 'bottom'),
    ('iPhone', const Size(390, 844), 'ios', 'bottom'),
    ('a tablet rail', const Size(1024, 1366), 'material', 'rail'),
  ]) {
    testWidgets("$name: the bar's chosen section has the accent color only when wanted", (t) async {
      await start(t, layout: 'touch', size: size, style: style);
      app.settings.set('nav.style', nav);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      bool accented() {
        final scheme = Theme.of(t.element(find.byType(Scaffold).first)).colorScheme;
        if (style == 'ios') {
          return find.byWidgetPredicate((w) => w is Icon && w.color == scheme.primary).evaluate().any((e) =>
              e.findAncestorWidgetOfExactType<BackdropFilter>() != null);
        }
        final pill = t.widgetList<NavigationIndicator>(find.byType(NavigationIndicator)).first.color;
        expect(pill, anyOf(scheme.primaryContainer, scheme.surfaceContainerHighest));
        return pill == scheme.primaryContainer;
      }

      expect(accented(), isFalse);
      app.settings.set('nav.accent', true);
      await t.pumpAndSettle();
      expect(accented(), isTrue);
      await t.pumpWidget(const SizedBox());
    });
  }
  for (final (name, size, nav) in [('iPhone', const Size(390, 844), 'bottom'), ('tablet', const Size(1024, 1366), 'top')]) {
    testWidgets('$name: the floating tab bar is frosted glass, or solid when turned off', (t) async {
      await start(t, layout: 'touch', size: size, style: 'ios');
      app.settings.set('nav.style', nav);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final glass = find.byWidgetPredicate((w) => w is BackdropFilter && w.enabled);
      expect(glass, findsAtLeast(1));
      for (final e in glass.evaluate()) {
        expect(find.ancestor(of: find.byWidget(e.widget), matching: find.byType(BackdropGroup)), findsAtLeast(1),
            reason: 'one backdrop read for the whole bar');
      }
      app.settings.set('nav.frosted', false);
      await t.pumpAndSettle();
      expect(glass, findsNothing);
    });
  }
}
