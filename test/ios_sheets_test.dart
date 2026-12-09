// Sheets and menus in the iOS style: inset sheets with a grabber and a ×, a segmented control
// for the library's Filter/Sort/Display, a menu's quick actions as one row of cells.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/library_screen.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

const screen = Size(390, 844);

Future<void> host(WidgetTester t, String style, void Function(BuildContext) open) async {
  t.view.physicalSize = screen;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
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
    home: Scaffold(body: Center(child: Builder(builder: (c) => TextButton(onPressed: () => open(c), child: const Text('Open'))))),
  ));
  await t.tap(find.text('Open'));
  await t.pumpAndSettle();
}

// Material's handle is private, so found by name.
final materialHandle = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_DragHandle');

Finder sheetCard() => find.ancestor(of: find.text('Inside'), matching: find.byWidgetPredicate((w) => w is Material && w.shape is RoundedRectangleBorder)).first;

void main() {
  testWidgets('iOS sheets float inset, round as the phone, with a grabber', (t) async {
    await host(t, 'ios', (c) => showPanel<void>(c, heightFactor: .5, handle: true, builder: (_) => const Text('Inside')));
    final r = t.getRect(sheetCard());
    expect(r.left, Glass.inset * 2);
    expect(r.right, screen.width - Glass.inset * 2);
    expect(r.bottom, screen.height - Glass.inset * 2);
    expect((t.widget<Material>(sheetCard()).shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(Radii.sheet));
    expect(materialHandle, findsNothing, reason: 'Apple’s grabber, not Material’s handle');
  });

  testWidgets('Material sheets keep their drag handle', (t) async {
    await host(t, 'material', (c) => showPanel<void>(c, heightFactor: .5, handle: true, builder: (_) => const Text('Inside')));
    expect(materialHandle, findsOneWidget);
  });

  testWidgets('iOS library options: segmented Filter/Sort/Display, closed by its ×', (t) async {
    await host(t, 'ios', (c) => showLibraryOptions(c, app.shelf.all));
    expect(find.byType(TabBar), findsNothing);
    expect(find.byType(AppSegments<int>), findsOneWidget);
    await t.tap(find.text('Sort'));
    await t.pumpAndSettle();
    expect(find.text('Unread'), findsNothing);
    await t.tap(find.byTooltip('Close'));
    await t.pumpAndSettle();
    expect(find.byType(AppSegments<int>), findsNothing);
  });

  testWidgets('Material library options keep their tabs and no ×', (t) async {
    await host(t, 'material', (c) => showLibraryOptions(c, app.shelf.all));
    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byTooltip('Close'), findsNothing);
  });

  testWidgets('iOS menus: quick actions in one row of cells, no boxes', (t) async {
    var ran = '';
    await host(t, 'ios', (c) => showActions(c, [
          MenuAct('Read', () => ran = 'read', icon: Icons.menu_book, quick: true),
          MenuAct('Details', () => ran = 'details', icon: Icons.info_outline, quick: true),
          MenuAct('Copy link', () {}, icon: Icons.link),
        ]));
    expect(find.byType(VerticalDivider), findsOneWidget);
    final read = t.getRect(find.text('Read')), details = t.getRect(find.text('Details'));
    expect(read.center.dy, details.center.dy);
    expect(find.ancestor(of: find.text('Read'), matching: find.byWidgetPredicate((w) => w is Material && w.borderRadius == BorderRadius.circular(Radii.md))),
        findsNothing);
    await t.tap(find.text('Details'));
    await t.pumpAndSettle();
    expect(ran, 'details');
  });
}
