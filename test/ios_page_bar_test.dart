// Page bars in the iOS style: buttons in one glass capsule (no blur on an opaque bar), switches
// beside it, ⋯ for more, the back chevron in a glass circle, content fading under the bar.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

Future<void> setUp(WidgetTester t, String style) async {
  t.view.physicalSize = const Size(390, 844);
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
}

Widget page({VoidCallback? onBack, bool toggle = false}) => Builder(
      builder: (context) => Pane(
        title: 'Shelf',
        onBack: onBack,
        actions: [
          if (toggle) Tooltip(message: 'On', child: AppSwitch(label: 'On', value: true, onChanged: (_) {})),
          BarAction(Icons.search, 'Search', () {}),
          MenuButton(moreIcon(context), 'More', () => [MenuAct('Refresh', () {})]),
        ],
        body: ListView(children: [for (var i = 0; i < 60; i++) ListTile(title: Text('Row $i'))]),
      ),
    );

Future<void> show(WidgetTester t, String style, Widget home) => t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: style == 'ios' ? TargetPlatform.iOS : TargetPlatform.android),
      home: home,
    ));

Finder fade() => find.descendant(of: find.byType(EdgeFade), matching: find.byType(AnimatedOpacity));

void main() {
  testWidgets('iOS: a page’s buttons share one glass capsule, with ⋯ for more and no blur on the opaque bar', (t) async {
    await setUp(t, 'ios');
    await show(t, 'ios', page());
    final group = find.byType(GlassGroup);
    expect(group, findsOneWidget);
    expect(find.descendant(of: group, matching: find.byTooltip('Search')), findsOneWidget);
    expect(find.descendant(of: group, matching: find.byIcon(Icons.more_horiz)), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsNothing);
    expect(t.getSize(group), const Size(2 * Glass.control, Glass.control));
    expect(find.byType(BackdropFilter), findsNothing);
    final right = t.getTopRight(group).dx;
    expect(right, 390 - Glass.margin);
  });

  testWidgets('iOS: a switch in the bar stays beside the capsule', (t) async {
    await setUp(t, 'ios');
    await show(t, 'ios', page(toggle: true));
    expect(find.descendant(of: find.byType(GlassGroup), matching: find.byType(AppSwitch)), findsNothing);
    expect(t.getTopRight(find.byType(AppSwitch)).dx, lessThan(t.getTopLeft(find.byType(GlassGroup)).dx));
  });

  testWidgets('iOS: content fades under the bar once scrolled', (t) async {
    await setUp(t, 'ios');
    await show(t, 'ios', page());
    expect(t.widget<AnimatedOpacity>(fade()).opacity, 0);
    await t.drag(find.text('Row 3'), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(t.widget<AnimatedOpacity>(fade()).opacity, 1);
    await t.drag(find.byType(ListView), const Offset(0, 2000));
    await t.pumpAndSettle();
    expect(t.widget<AnimatedOpacity>(fade()).opacity, 0);
  });

  testWidgets('iOS: a page opened from another has its back chevron in a glass circle', (t) async {
    await setUp(t, 'ios');
    await show(t, 'ios', Builder(builder: (c) => TextButton(onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => page())), child: const Text('Open'))));
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    final back = find.ancestor(of: find.byType(BackButton), matching: find.byType(GlassGroup));
    expect(back, findsOneWidget);
    expect(t.getSize(back), const Size.square(Glass.control));
    expect(t.getTopLeft(back).dx, Glass.margin);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('Material keeps bare icons, ⋮ and no fade', (t) async {
    await setUp(t, 'material');
    await show(t, 'material', page());
    expect(find.byType(GlassGroup), findsNothing);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.byType(EdgeFade), findsNothing);
  });
}
