// Grouped lists in the iOS style: rounder sections, plain grey headings, hairlines that start
// where the row's text does. Apple's slider. Material keeps its own.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

Future<void> host(WidgetTester t, String style, Widget child) async {
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('ui.style', style);
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(platform: style == 'ios' ? TargetPlatform.iOS : TargetPlatform.android),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ));
}

final section = Section(title: 'Look', children: [
  FieldRow(title: 'Plain', control: const SizedBox()),
  FieldRow(title: 'With icon', leading: const Icon(Icons.palette_outlined), control: const SizedBox()),
  FieldRow(title: 'With picture', leading: const SizedBox.square(dimension: 40), leadingWidth: 40, control: const SizedBox()),
  ListTile(leading: const Icon(Icons.book_outlined), title: const Text('Tile'), onTap: () {}),
]);

List<Divider> dividers(WidgetTester t) => t.widgetList<Divider>(find.byType(Divider)).toList();

// Found by name: material_ui doesn't export Cupertino's slider.
final appleSlider = find.byWidgetPredicate((w) => w.runtimeType.toString() == 'CupertinoSlider');

void main() {
  testWidgets('iOS sections: rounder, hairlines from the text, grey heading', (t) async {
    await host(t, 'ios', section);
    final card = t.widget<Material>(find.descendant(of: find.byType(Section), matching: find.byType(Material)).first);
    expect((card.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(Radii.group));
    expect([for (final d in dividers(t)) d.indent], [16 + 24 + 12, 16 + 40 + 12, 16 + 24 + 16]);
    expect(dividers(t).every((d) => d.thickness == .5), isTrue);
    final heading = t.widget<Text>(find.text('Look'));
    expect(heading.style!.fontWeight, FontWeight.w500);
    expect(t.getTopLeft(find.text('Look')).dx, t.getTopLeft(find.text('Plain')).dx, reason: 'in line with the rows’ text');
    // Where the hairline starts is where the text is.
    final start = t.getTopLeft(find.byType(Section)).dx;
    expect(t.getTopLeft(find.text('With icon')).dx - start, 16 + 24 + 12);
    expect(t.getTopLeft(find.text('With picture')).dx - start, 16 + 40 + 12);
    expect(t.getTopLeft(find.text('Tile')).dx - start, 16 + 24 + 16);
  });

  testWidgets('Material sections keep full-width lines and the bold heading', (t) async {
    await host(t, 'material', section);
    final card = t.widget<Material>(find.descendant(of: find.byType(Section), matching: find.byType(Material)).first);
    expect((card.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(Radii.md));
    expect(dividers(t).every((d) => d.indent == null && d.thickness == 1), isTrue);
    expect(t.widget<Text>(find.text('Look')).style!.fontWeight, FontWeight.w700);
  });

  testWidgets('sliders: Apple’s in the iOS style, Material’s otherwise', (t) async {
    var v = .3;
    Widget slider() => SizedBox(width: 300, child: StatefulBuilder(builder: (_, set) => AppSlider(value: v, onChanged: (x) => set(() => v = x))));
    await host(t, 'ios', slider());
    expect(appleSlider, findsOneWidget);
    await t.tapAt(t.getCenter(appleSlider) + const Offset(100, 0));
    await t.pump();
    await host(t, 'material', slider());
    expect(appleSlider, findsNothing);
    expect(find.byType(Slider), findsOneWidget);
  });
}
