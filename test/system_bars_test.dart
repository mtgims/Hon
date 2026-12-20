import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a page opened over the shell keeps the navigation bar see-through when the theme changes', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
    t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    app.settings
      ..set('ui.layout', 'touch')
      ..set('ui.style', 'material')
      ..set('theme.mode', 'dark')
      ..set('theme.animations', false);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(SystemChrome.latestStyle?.systemNavigationBarColor, Colors.transparent);

    t.state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => Scaffold(appBar: AppBar(title: const Text('Over the shell')))));
    await t.pumpAndSettle();
    app.settings.set('theme.mode', 'light');
    await t.pumpAndSettle();
    final style = SystemChrome.latestStyle!;
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.systemNavigationBarDividerColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
    expect(style.systemNavigationBarIconBrightness, Brightness.dark, reason: 'dark icons on the light theme');
  });
}
