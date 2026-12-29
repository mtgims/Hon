// Settings screens in the Android style on phones and tablets: Material 3 Expressive's grouped
// list, a tile per row with big corners at a group's ends and small ones between. Other screens,
// the iOS style and desktop keep their sections.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart' show SideItem;
import 'package:material_ui/material_ui.dart';

Future<void> host(WidgetTester t, String style, Widget child, {String layout = 'touch'}) async {
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.animations', false);
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(platform: style == 'ios' ? TargetPlatform.iOS : TargetPlatform.android),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ));
}

Section rows(List<String> titles) => Section(title: 'Look', children: [for (final r in titles) FieldRow(title: r, control: const SizedBox())]);

/// Each tile's top and bottom corner radius, top to bottom.
List<(double, double)> corners(WidgetTester t) => [
      for (final e in find.byType(SettingsTile).evaluate())
        switch ((t.widget<Material>(find.descendant(of: find.byWidget(e.widget), matching: find.byType(Material)).first).shape! as RoundedRectangleBorder)
            .borderRadius as BorderRadius) {
          final r => (r.topLeft.x, r.bottomLeft.x),
        },
    ];

void main() {
  testWidgets('a settings group is a tile per row, round at its ends, 2 apart', (t) async {
    await host(t, 'material', SettingsLook(child: rows(['One', 'Two', 'Three'])));
    expect(corners(t), [(24.0, 4.0), (4.0, 4.0), (4.0, 24.0)]);
    expect(find.byType(Divider), findsNothing);
    final tiles = find.byType(SettingsTile);
    final firstBottom = t.getBottomLeft(find.descendant(of: tiles.at(0), matching: find.byType(Material)).first).dy;
    final secondTop = t.getTopLeft(find.descendant(of: tiles.at(1), matching: find.byType(Material)).first).dy;
    expect(secondTop - firstBottom, 2);
  });

  testWidgets('a group of one row is round all round', (t) async {
    await host(t, 'material', SettingsLook(child: rows(['Only'])));
    expect(corners(t), [(24.0, 24.0)]);
  });

  testWidgets('a row a setting hides gives its round corner to the row now last', (t) async {
    final show = ValueNotifier(true);
    await host(t, 'material', SettingsLook(child: ValueListenableBuilder(valueListenable: show, builder: (_, s, _) => rows(['One', 'Two', if (s) 'Three']))));
    expect(corners(t).last, (4.0, 24.0));
    show.value = false;
    await t.pump();
    expect(corners(t), [(24.0, 4.0), (4.0, 24.0)]);
  });

  testWidgets('outside settings screens and in the iOS style, sections stay one card', (t) async {
    await host(t, 'material', rows(['One', 'Two']));
    expect(find.byType(SettingsTile), findsNothing);
    await host(t, 'ios', SettingsLook(child: rows(['One', 'Two'])));
    expect(find.byType(SettingsTile), findsNothing);
  });

  testWidgets('on desktop, settings screens keep plain sections', (t) async {
    await host(t, 'material', SettingsLook(child: rows(['One', 'Two'])), layout: 'desktop');
    expect(find.byType(SettingsTile), findsNothing);
    t.view.physicalSize = const Size(1400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SettingsScreen())));
    await t.pump();
    expect(find.byType(SettingsTile), findsNothing);
    expect(find.widgetWithText(SideItem, 'Appearance'), findsOneWidget, reason: 'the categories are sidebar rows, as in the app\'s sidebar');
  });

  testWidgets('settings are found without their accents', (t) async {
    await host(t, 'material', const SizedBox(), layout: 'desktop');
    t.view.physicalSize = const Size(1400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    setLanguage('es-419');
    addTearDown(() => setLanguage('en'));
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SettingsScreen())));
    await t.pump();
    await t.enterText(find.byType(TextField).first, 'ajuste de pagina');
    await t.pumpAndSettle();
    expect(find.text('Ajuste de página'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an icon at the start of a settings row sits in a circle', (t) async {
    await host(t, 'material', SettingsLook(child: Section(children: [FieldRow(title: 'Theme', leading: const Icon(Icons.contrast), control: const SizedBox())])));
    final circle = t.widget<Container>(find.ancestor(of: find.byIcon(Icons.contrast), matching: find.byType(Container)).first);
    expect((circle.decoration! as BoxDecoration).shape, BoxShape.circle);
  });

  testWidgets('a row dragged to a new place takes that place’s corners', (t) async {
    await host(t, 'material', SettingsLook(child: ListenableBuilder(listenable: app.settings, builder: (_, _) => const NavPage())));
    final shown = [...app.settings.nav];
    final handle = find.byIcon(Icons.drag_indicator).first;
    final rowHeight = t.getSize(find.byType(SettingsTile).at(1)).height;
    final g = await t.startGesture(t.getCenter(handle));
    for (var i = 0; i < 20; i++) {
      await g.moveBy(Offset(0, rowHeight * 1.6 / 20));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pumpAndSettle();
    expect(app.settings.nav.take(3), [shown[1], shown[2], shown[0]]);
    final n = shown.length;
    expect(corners(t).take(n), [(24.0, 4.0), for (var i = 1; i < n - 1; i++) (4.0, 4.0), (4.0, 24.0)]);
  });

  testWidgets('a long page shows its main settings, and the rest under More options', (t) async {
    await host(t, 'material', const SettingsLook(child: OptList('Downloads')));
    expect(find.text('Save as'), findsOneWidget);
    expect(find.text('Folder template'), findsNothing);
    await t.tap(find.text('More options'));
    await t.pump();
    expect(find.text('Folder template'), findsOneWidget);
    await t.tap(find.text('More options'));
    await t.pump();
    expect(find.text('Folder template'), findsNothing);
  });

  testWidgets('the three name templates are together under Files', (t) async {
    await host(t, 'material', const SettingsLook(child: OptList('Downloads')));
    await t.ensureVisible(find.text('More options'));
    await t.tap(find.text('More options'));
    await t.pump();
    double y(String text) => t.getTopLeft(find.text(text)).dy;
    for (final name in ['Folder template', 'Chapter folder template', 'Page file template']) {
      expect(y(name), allOf(greaterThan(y('Files')), lessThan(y('Transfers'))), reason: name);
    }
  });

  testWidgets('a changed setting is among the first ones the next time, and stays put meanwhile', (t) async {
    await host(t, 'material', const SettingsLook(child: OptList('Downloads')));
    app.settings.set('dl.galleries', 7);
    await t.pump();
    expect(find.text('Downloads at once'), findsNothing);
    await t.pumpWidget(const SizedBox());
    Widget page() => const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: OptList('Downloads'))));
    await t.pumpWidget(page());
    expect(find.text('Downloads at once'), findsOneWidget);
    app.settings.set('dl.galleries', null);
    await t.pump();
    expect(find.text('Downloads at once'), findsOneWidget, reason: 'no row leaves while the page is open');
  });

  testWidgets('what decides which titles are hidden is all in view', (t) async {
    await host(t, 'material', const SettingsLook(child: OptList('Filter behavior')));
    expect(find.byType(OptTile), findsNWidgets(13));
    expect(find.text('More options'), findsNothing);
  });
}
