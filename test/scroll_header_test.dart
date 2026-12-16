import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/lists.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'favorites_test.dart' show FolderSource, start;
import 'package:hon/core/work.dart';

// On touch the toolbar is the list's first item: it moves exactly with the finger, the list
// never resizes by itself, and the small icons fade into the bar as it goes under.

class ManyFavorites extends FolderSource {
  final queries = <String>[];
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    queries.add(query);
    return ResultPage([for (var i = 0; i < 80; i++) Gallery(source: id, id: '$i', title: 'Favorite $i', pages: 3)]);
  }
}

Future<void> openFavorites(WidgetTester t, {required Size size, required String style}) async {
  await start(t, layout: 'touch', size: size, style: style);
  app.sources['folders'] = ManyFavorites();
  app.settings.nav = ['favorites', 'home', 'settings'];
  await t.pumpWidget(const ReaderApp());
  await t.pumpAndSettle();
  nav.go('favorites');
  await t.pumpAndSettle();
}

final field = find.ancestor(of: find.text('Search favorites'), matching: find.byType(TextField));
final compactSearch = find.byTooltip('Search favorites');

ScrollPosition listPosition(WidgetTester t) => Scrollable.of(t.element(field)).position;

double opacityOf(WidgetTester t, Finder f) =>
    t.widgetList<Opacity>(find.ancestor(of: f, matching: find.byType(Opacity))).fold(1.0, (a, o) => a * o.opacity);

void main() {
  for (final (name, size, style) in const [
    ('Android phone', Size(390, 844), 'material'),
    ('Android phone in landscape', Size(844, 390), 'material'),
    ('iPhone', Size(390, 844), 'ios'),
    ('tablet', Size(1024, 1366), 'material'),
    ('iPad', Size(820, 1180), 'ios'),
  ]) {
    testWidgets('favorites: the toolbar scrolls with the finger and its icons come into the bar: $name', (t) async {
      await openFavorites(t, size: size, style: style);
      final list = find.byWidget(Scrollable.of(t.element(field)).widget);
      final edge = t.getTopLeft(list).dy, room = t.getSize(list).height, top = t.getTopLeft(field).dy;
      expect(compactSearch, findsNothing, reason: 'at the top the full toolbar is there, no icons');

      final pos = listPosition(t);
      final header = t.getSize(find.byType(PaneHeader)).height;
      for (final px in [10.0, 37.0, header / 2]) {
        pos.jumpTo(px);
        await t.pump();
        expect(t.getTopLeft(field).dy, closeTo(top - px, .5), reason: 'moves with the list, 1:1');
        expect((t.getTopLeft(list).dy, t.getSize(list).height), (edge, room), reason: 'the list never resizes');
      }
      expect(opacityOf(t, compactSearch), closeTo(.5, .02), reason: 'icons half in, halfway through');

      await t.drag(list, const Offset(0, -1200));
      await t.pumpAndSettle();
      expect(opacityOf(t, compactSearch), 1, reason: 'header gone, icons in the bar');
      expect(t.getTopLeft(list).dy, edge, reason: 'its top stays put (a bottom bar may make way below)');
      if (style == 'ios' && size.shortestSide < 600) {
        final small = find.byWidgetPredicate((w) => w is Text && w.data == 'Favorites' && (w.style?.fontSize ?? 0) > 14 && (w.style?.fontSize ?? 99) < 30);
        expect(small, findsOneWidget, reason: 'the small title is in the bar');
        expect(opacityOf(t, small), 1);
      }

      await t.tap(compactSearch);
      await t.pumpAndSettle();
      expect(t.getTopLeft(field).dy, closeTo(top, .5), reason: 'the search icon scrolls the toolbar back');
      expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>(), isNotNull, reason: 'and focuses it');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('iPhone: the large title is in the list and the small one fades in as it goes', (t) async {
    await openFavorites(t, size: const Size(390, 844), style: 'ios');
    final large = find.byWidgetPredicate((w) => w is Text && w.data == 'Favorites' && (w.style?.fontSize ?? 0) >= 30);
    expect(large, findsOneWidget);
    expect(find.ancestor(of: large, matching: find.byType(Scrollable)), findsWidgets, reason: 'inside the list');
    final small = find.byWidgetPredicate((w) => w is Text && w.data == 'Favorites' && (w.style?.fontSize ?? 0) > 14 && (w.style?.fontSize ?? 99) < 30);
    expect(opacityOf(t, small), 0);
    listPosition(t).jumpTo(20);
    await t.pump();
    expect(opacityOf(t, small), closeTo(.5, .01));
    listPosition(t).jumpTo(60);
    await t.pump();
    expect(opacityOf(t, small), 1);
    await t.pumpWidget(const SizedBox());
  });

  for (final width in const [375.0, 390.0, 430.0]) {
    testWidgets('iPhone $width: the small title never goes under the bar\'s buttons', (t) async {
      await openFavorites(t, size: Size(width, 844), style: 'ios');
      app.downloads.tasks.addAll([for (var i = 0; i < 40; i++) DlTask(Gallery(source: 'none', id: '$i', title: 'Download $i', pages: 3), DlStatus.done)]);
      app.settings.nav = ['favorites', 'library', 'downloads', 'settings'];
      await t.runAsync(() async {
        for (var i = 0; i < 30; i++) {
          final d = await Directory(p.join(app.library.root(), 'Saved $i')).create(recursive: true);
          await File(p.join(d.path, '1.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
        }
        await app.library.scan();
      });
      app.shelf.addAll([for (final i in app.library.items) i.gallery]);
      for (final (page, title, view) in const [
        ('favorites', 'Favorites', ''),
        ('library', 'Library', ''),
        ('downloads', 'Downloads', 'queue'),
        ('downloads', 'Downloads', 'saved'),
      ]) {
        if (view.isNotEmpty) downloadsView.value = view;
        nav.go(page);
        await t.pumpAndSettle();
        final small = find.byWidgetPredicate((w) => w is Text && w.data == title && (w.style?.fontSize ?? 0) > 14 && (w.style?.fontSize ?? 99) < 30);
        final list = Scrollable.of(t.element(find.byType(PaneHeader))).position;
        for (final px in [10.0, 40.0, 70.0, 400.0]) {
          list.jumpTo(px.clamp(0.0, list.maxScrollExtent));
          await t.pump();
          final text = t.getRect(small);
          final buttons = find.descendant(of: find.byType(NavigationToolbar), matching: find.byType(Tooltip));
          expect(buttons, findsWidgets);
          for (final b in t.widgetList<Tooltip>(buttons)) {
            final r = t.getRect(find.byWidget(b));
            if (r.width == 0) continue; // still folded away
            expect(r.overlaps(text), isFalse, reason: '$page at $px: "${b.message}" $r over the title $text');
          }
          expect(text.width, greaterThan(40), reason: 'the title still reads');
        }
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a search keeps its text while the results reload under it', (t) async {
    await openFavorites(t, size: const Size(390, 844), style: 'material');
    await t.enterText(field, 'blue');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect((app.sources['folders'] as ManyFavorites).queries.last, 'blue');
    expect(find.text('blue'), findsOneWidget, reason: 'the box moved into the new list with its text');
    expect(find.text('Favorite 0'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('downloads: the chips scroll away, the filter icon stays once the list dropped them', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.downloads.tasks.addAll([for (var i = 0; i < 60; i++) DlTask(Gallery(source: 'none', id: '$i', title: 'Download $i', pages: 3), DlStatus.done)]);
    app.settings.nav = ['downloads', 'home', 'settings'];
    downloadsView.value = 'queue';
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('downloads');
    await t.pumpAndSettle();
    final filter = find.byTooltip('Show: All');
    expect(filter, findsNothing);
    final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.drag(list, const Offset(0, -3000));
    await t.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing, reason: 'the lazy list let the chips go');
    expect(opacityOf(t, filter), 1, reason: 'the filter is in the bar');
    await t.tap(filter);
    await t.pumpAndSettle();
    await t.tap(find.text('Finished').last);
    await t.pumpAndSettle();
    expect(find.byTooltip('Show: Finished'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
