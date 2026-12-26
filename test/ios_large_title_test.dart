// A main page's large title in the iOS style sits in the bar beside its buttons, as on Apple's
// own main pages, and takes its own line below only when it doesn't fit there.

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/library_top.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'support/fonts.dart';
import 'ios_page_bar_test.dart' as bar show setUp, show;

Widget page(String title) => Builder(
      builder: (context) => Pane(
        title: title,
        actions: [
          BarAction(Icons.search, 'Search', () {}),
          BarAction(Icons.filter_list, 'Filter', () {}),
          MenuButton(moreIcon(context), 'More', () => [MenuAct('Refresh', () {})]),
        ],
        body: ListView(children: [for (var i = 0; i < 60; i++) ListTile(title: Text('Row $i'))]),
      ),
    );

/// The large title: the biggest text with that string.
Finder large(String title) => find.byWidgetPredicate((w) => w is Text && w.data == title && (w.style?.fontSize ?? 0) > 30);

void main() {
  testWidgets('iOS: a title that fits sits in line with the button capsule', (t) async {
    await realFonts(t);
    await bar.setUp(t, 'ios');
    await bar.show(t, 'ios', page('Shelf'));
    final group = find.byType(GlassGroup);
    expect(t.getCenter(large('Shelf')).dy, closeTo(t.getCenter(group).dy, 1));
    expect(t.getTopLeft(large('Shelf')).dx, 18);
    expect(t.getTopLeft(find.byType(ListView)).dy, Glass.bar, reason: 'no empty row above the list');
  });

  testWidgets('iOS: scrolled, the large title gives way to the small centred one', (t) async {
    await realFonts(t);
    await bar.setUp(t, 'ios');
    await bar.show(t, 'ios', page('Shelf'));
    double opacity(Finder f) => t.widget<AnimatedOpacity>(find.ancestor(of: f, matching: find.byType(AnimatedOpacity)).first).opacity;
    final small = find.byWidgetPredicate((w) => w is Text && w.data == 'Shelf' && (w.style?.fontSize ?? 99) < 30);
    expect(opacity(large('Shelf')), 1);
    expect(opacity(small), 0);
    await t.drag(find.text('Row 3'), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(opacity(large('Shelf')), 0);
    expect(opacity(small), 1);
    expect(t.getCenter(small).dx, 195);
  });

  testWidgets('iOS: a title too long for the bar takes its own line below', (t) async {
    await realFonts(t);
    await bar.setUp(t, 'ios');
    await bar.show(t, 'ios', page('Configuración de la biblioteca'));
    expect(t.getTopLeft(large('Configuración de la biblioteca')).dy, greaterThanOrEqualTo(t.getBottomLeft(find.byType(GlassGroup)).dy));
  });

  testWidgets('iOS Library on the owner’s phone (375 dp, text 1.25×): the categories beside the buttons', (t) async {
    await realFonts(t);
    await start(t, layout: 'touch', size: const Size(375, 812), style: 'ios');
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final group = find.byType(GlassGroup).first;
    expect(t.getCenter(find.text('All')).dy, closeTo(t.getCenter(group).dy, 1));
    expect(t.getRect(find.byType(CategoryLine)).right, lessThanOrEqualTo(t.getRect(group).left));
    expect(large('Library'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
