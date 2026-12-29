import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> tabs(WidgetTester t, {bool animations = true}) async {
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings.set('theme.motion', animations ? 'on' : 'off');
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark, desktop: false),
      home: const Scaffold(body: DefaultTabController(length: 2, child: TabBar(tabs: [Tab(text: 'One', height: 42), Tab(text: 'Two', height: 42)]))),
    ));
  }

  RenderObject ink(WidgetTester t) => t.renderObject(find.descendant(of: find.byType(Scaffold), matching: find.byType(Material)).first);

  /// The pill's color, wherever it's drawn. Two tabs share the test screen's 800, and the bar is
  /// 42 + 2 for its line.
  Color? pill(WidgetTester t) {
    Color? found;
    expect(ink(t), paints..everything((method, args) {
      if (method == #drawRRect && args[0] == RRect.fromLTRBR(4, 5, 396, 37, const Radius.circular(16))) found = (args[1] as Paint).color;
      return true;
    }));
    return found;
  }

  testWidgets('a held tab shows a pill clear of the line, and letting go takes it away', (t) async {
    await tabs(t);
    final g = await t.startGesture(t.getCenter(find.text('Two')));
    await t.pump(const Duration(milliseconds: 150));
    await t.pump(const Duration(milliseconds: 200));
    expect(pill(t), isSameColorAs(Theme.of(t.element(find.text('Two'))).colorScheme.primary.withValues(alpha: .16)));
    await g.up();
    await t.pumpAndSettle();
    expect(pill(t), isNull);
  });

  testWidgets('a quick tap shows it too, and a scroll that starts on a tab clears it', (t) async {
    await tabs(t);
    await t.tap(find.text('Two'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    expect(pill(t)!.a, greaterThan(0));
    await t.pumpAndSettle();
    expect(pill(t), isNull);
    final g = await t.startGesture(t.getCenter(find.text('Two')));
    await t.pump(const Duration(milliseconds: 300));
    await g.cancel();
    await t.pumpAndSettle();
    expect(pill(t), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('leaving the page mid-press is fine, and with animations off nothing shows', (t) async {
    await tabs(t);
    await t.startGesture(t.getCenter(find.text('Two')));
    await t.pump(const Duration(milliseconds: 150));
    await t.pumpWidget(const SizedBox());
    expect(t.takeException(), isNull);
    await tabs(t, animations: false);
    await t.startGesture(t.getCenter(find.text('Two')));
    await t.pump(const Duration(milliseconds: 150));
    await t.pump(const Duration(milliseconds: 300));
    expect(pill(t), isNull);
  });
}
