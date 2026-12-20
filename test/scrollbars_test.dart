import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('on desktop a long list has no scrollbar unless Appearance › Scrollbars asks for one', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    t.view.physicalSize = const Size(1400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings.set('theme.animations', false);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    t.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: ListView(children: [for (var i = 0; i < 100; i++) ListTile(title: Text('Row $i'))]))));
    await t.pumpAndSettle();
    await t.drag(find.text('Row 3'), const Offset(0, -300));
    await t.pump();
    expect(find.byType(Scrollbar), findsNothing, reason: 'hidden by default, also while scrolling');

    app.settings.set('theme.scrollbars', 'scrolling');
    await t.pumpAndSettle();
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(Theme.of(t.element(find.text('Row 8'))).scrollbarTheme.thumbVisibility?.resolve({}), false);

    app.settings.set('theme.scrollbars', 'always');
    await t.pumpAndSettle();
    expect(Theme.of(t.element(find.text('Row 8'))).scrollbarTheme.thumbVisibility?.resolve({}), true);
    debugDefaultTargetPlatformOverride = null;
  });
}
