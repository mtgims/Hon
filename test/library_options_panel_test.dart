import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/picked_series.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' show start;

void main() {
  Gallery title(String id, String name, {String source = 'plain'}) => Gallery(source: source, id: id, title: name, kind: 'series',
      chapters: [Chapter(id: '1', title: '', number: 1, pages: 4)]);
  final open = find.byTooltip('Filter, sort and display'), panel = find.byType(SidePanel);
  Finder inPanel(String s) => find.descendant(of: panel, matching: find.text(s));
  List<String> shown(WidgetTester t) => [for (final c in t.widgetList<GalleryCard>(find.byType(GalleryCard))) c.gallery.title];

  Future<void> library(WidgetTester t, {Size size = const Size(1400, 1300)}) async {
    await start(t, layout: 'desktop', size: size);
    app.shelf
      ..add(title('b', 'Beta', source: 'other'))
      ..add(title('a', 'Alpha'));
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
  }

  testWidgets('on computers the options open beside the list, which follows each change', (t) async {
    await library(t);
    expect(find.byType(PickedSeries), findsOneWidget);
    final cards = t.getRect(find.byType(GalleryCard).first);
    await t.tap(open);
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(PickedSeries), findsNothing);
    for (final s in ['Filter', 'Sort', 'Display', 'Most unread', 'Cover size']) {
      expect(inPanel(s), findsOneWidget, reason: s);
    }
    expect(t.getRect(find.byType(GalleryCard).first), cards, reason: 'the list moved');

    await t.tap(inPanel('Source').first);
    await t.pumpAndSettle();
    await t.tap(find.text('other').last);
    await t.pumpAndSettle();
    expect(shown(t), ['Beta']);
    expect(panel, findsOneWidget);
    await t.tap(inPanel('Clear filters'));
    await t.pumpAndSettle();
    expect(shown(t), unorderedEquals(['Alpha', 'Beta']));
    await t.tap(inPanel('Title'));
    await t.pumpAndSettle();
    expect(shown(t), ['Alpha', 'Beta']);

    await t.tap(find.byType(GalleryCard).last);
    await t.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.byType(PickedSeries), findsOneWidget);
  });

  testWidgets('a title picked before that a filter brings back leaves the options open', (t) async {
    await library(t);
    await t.tap(find.byType(GalleryCard).first);
    await t.pumpAndSettle();
    await t.tap(open);
    await t.pumpAndSettle();
    await t.tap(inPanel('Downloaded'));
    await t.pumpAndSettle();
    expect(shown(t), isEmpty);
    expect(panel, findsOneWidget);
    await t.tap(inPanel('Downloaded'));
    await t.pumpAndSettle();
    expect(shown(t), hasLength(2));
    expect(panel, findsOneWidget);
  });

  testWidgets('its button, its × and Escape close the options', (t) async {
    await library(t);
    for (final close in [
      () => t.tap(open),
      () => t.tap(find.descendant(of: panel, matching: find.byTooltip('Close'))),
      () => t.sendKeyEvent(LogicalKeyboardKey.escape),
    ]) {
      await t.tap(open);
      await t.pumpAndSettle();
      expect(panel, findsOneWidget);
      await close();
      await t.pumpAndSettle();
      expect(panel, findsNothing);
    }
  });

  testWidgets('the options follow the category shown', (t) async {
    await library(t);
    final reading = app.shelf.addCategory('Reading');
    await t.pumpAndSettle();
    await t.tap(open);
    await t.pumpAndSettle();
    expect(inPanel('All'), findsOneWidget);
    nav.libraryTab.value = reading.id;
    await t.pumpAndSettle();
    expect(inPanel('Reading'), findsOneWidget);
    await t.tap(inPanel('Unread'));
    await t.pumpAndSettle();
    expect(reading.filter, {'unread': true});
    expect(app.shelf.all.filter, isEmpty);
  });

  testWidgets('titles can be selected with the options open in a narrow window', (t) async {
    await library(t, size: const Size(640, 1300));
    await t.tap(open);
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(find.byType(GalleryCard).first);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(panel, findsOneWidget);
    final count = find.bySemanticsLabel(RegExp('selected'));
    expect(t.getSemantics(count).label, '1 selected');
    await t.ensureVisible(find.text('Select all'));
    await t.pumpAndSettle();
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    expect(t.getSemantics(count).label, '2 selected');
    await t.tap(find.byTooltip('Clear (Esc)'));
    await t.pumpAndSettle();
    expect(count, findsNothing);
  });

  for (final width in [940.0, 640.0]) {
    testWidgets('a window $width wide keeps the list beside the options', (t) async {
      await library(t, size: Size(width, 1300));
      await t.tap(open);
      await t.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(GalleryCard).hitTestable(), findsWidgets);
      expect(t.getRect(find.byType(GalleryCard).first).right, lessThan(t.getRect(panel).left));
    });
  }
}
