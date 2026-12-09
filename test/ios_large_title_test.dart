// A main page's large title in the iOS style sits in the bar beside its buttons, as on Apple's
// own main pages, and takes its own line below only when it doesn't fit there.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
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

// Whether a title fits is measured, so these need real letters, not the test font's squares.
// The iOS theme asks for Apple's fonts; Roboto stands in under their names.
final _fonts = '${File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path}/bin/cache/artifacts/material_fonts';
var _loaded = false;
Future<void> realFonts(WidgetTester t) => t.runAsync(() async {
      if (_loaded) return;
      _loaded = true;
      Future<ByteData> f(String w) async => ByteData.sublistView(await File('$_fonts/Roboto-$w.ttf').readAsBytes());
      for (final family in ['Roboto', 'CupertinoSystemDisplay', 'CupertinoSystemText', '.SF UI Display', '.SF UI Text']) {
        final l = FontLoader(family);
        for (final w in ['Regular', 'Medium', 'Bold']) {
          l.addFont(f(w));
        }
        await l.load();
      }
    });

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

  testWidgets('iOS Library on the owner’s phone (375 dp, text 1.25×): title beside the buttons', (t) async {
    await realFonts(t);
    await start(t, layout: 'touch', size: const Size(375, 812), style: 'ios');
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final group = find.byType(GlassGroup).first;
    expect(t.getCenter(large('Library')).dy, closeTo(t.getCenter(group).dy, 1));
    expect(large('Library'), findsOneWidget, reason: 'not again in the list header');
    expect(t.takeException(), isNull);
  });
}
