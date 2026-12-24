import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const files = MethodChannel('hon/files');
  late Directory dir;
  late List<MethodCall> calls;

  // The picker answers like Android's: the place chosen, or null when the user backs out.
  Future<void> start(WidgetTester t, {required String? picked}) async {
    t.view.physicalSize = const Size(400, 860);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hon-export');
      addTearDown(() => dir.deleteSync(recursive: true));
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
      await Directory(app.root).create(recursive: true);
    });
    app.settings
      ..set('ui.layout', 'touch')
      ..set('theme.animations', false)
      ..set('reader.background', 'white')
      ..languageAsked = true
      ..adultAsked = true;
    calls = [];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (c) async {
      calls.add(c);
      return picked;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null));
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Backup and reset');
    await t.pumpAndSettle();
  }

  Future<void> exportSettings(WidgetTester t) async {
    await t.tap(find.widgetWithText(OutlinedButton, 'Export…').first);
    await t.pumpAndSettle();
  }

  testWidgets('exporting settings on a phone asks the system where to save, and writes nothing into the library', (t) async {
    await start(t, picked: 'Download/hon_settings.json');
    app.settings.set('reader.background', 'gray');
    await exportSettings(t);

    expect(calls.map((c) => c.method), ['save']);
    final args = calls.single.arguments as Map;
    expect(args['name'], 'hon_settings.json');
    expect(args['mime'], 'application/json');
    expect(jsonDecode(utf8.decode(args['bytes'] as Uint8List)), containsPair('reader.background', 'gray'));
    expect(find.text('Saved to Download/hon_settings.json'), findsOneWidget);
    expect(Directory(app.root).listSync(), isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('backing out of the save dialog saves nothing and says nothing', (t) async {
    await start(t, picked: null);
    await exportSettings(t);

    expect(calls, hasLength(1));
    expect(find.textContaining('Saved to'), findsNothing);
    expect(Directory(app.root).listSync(), isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });
}
