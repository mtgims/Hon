import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:hon/main.dart';
import 'package:hon/platform/motion.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> start(WidgetTester t, {FakeAccessibilityFeatures system = const FakeAccessibilityFeatures()}) async {
    t.platformDispatcher.accessibilityFeaturesTestValue = system;
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
  }

  bool still(WidgetTester t) => MediaQuery.disableAnimationsOf(t.element(find.byType(Scaffold).first));

  testWidgets("Hon follows the system's reduced motion as it changes, unless told otherwise", (t) async {
    await start(t);
    expect((Motion.on, still(t)), (true, false));

    t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    await t.pump();
    expect((Motion.on, still(t)), (false, true));
    expect(Motion.of(Motion.slow), Duration.zero);

    app.settings.set('theme.motion', 'on');
    await t.pump();
    expect((Motion.on, still(t)), (true, false));

    t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    app.settings.set('theme.motion', 'off');
    await t.pump();
    expect((Motion.on, still(t)), (false, true));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("iOS' Reduce Motion counts, from the start", (t) async {
    await start(t, system: const FakeAccessibilityFeatures(reduceMotion: true));
    expect((Motion.on, still(t)), (false, true));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the theme is the same object until the answer changes', (t) async {
    await start(t);
    ThemeData theme() => buildTheme(Brightness.light, desktop: false);
    final moving = theme();
    expect(theme(), same(moving));
    Motion.reduced.value = true;
    final quiet = theme();
    expect(quiet, isNot(same(moving)));
    expect(theme(), same(quiet));
    Motion.reduced.value = false;
    expect(theme(), same(moving));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Windows and macOS are asked, and say when it changes', (t) async {
    const channel = MethodChannel('hon/motion');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async => c.method == 'reduced' ? true : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final said = <bool>[];
    await listenForMotion(said.add, here: true);
    await messenger.handlePlatformMessage('hon/motion', const StandardMethodCodec().encodeMethodCall(const MethodCall('changed', false)), (_) {});
    expect(said, [true, false]);
  });

  group('the switch of before', () {
    Future<Settings> read(Map<String, Object?> file) async {
      final d = await Directory.systemTemp.createTemp('hon_motion');
      addTearDown(() => d.deleteSync(recursive: true));
      File('${d.path}/settings.json').writeAsStringSync(jsonEncode(file));
      final s = Settings(JsonFile('${d.path}/settings.json'));
      await s.load();
      return s;
    }

    test('turned off stays off, and on follows the system', () async {
      expect((await read({'theme.animations': false, 'settings.version': 2})).s('theme.motion'), 'off');
      expect((await read({'theme.animations': true, 'settings.version': 2})).s('theme.motion'), 'system');
      expect((await read({'settings.version': 2})).s('theme.motion'), 'system');
    });

    test('of the marks on covers: off stays off, and on follows the new default', () async {
      final off = await read({'grid.badgeLang': false, 'grid.badgeSaved': false, 'settings.version': 3});
      expect((off.s('grid.language'), off.s('grid.saved')), ('never', 'never'));
      expect(off.export().keys, isNot(contains('grid.badgeLang')));
      final on = await read({'grid.badgeLang': true, 'settings.version': 3});
      expect((on.s('grid.language'), on.s('grid.saved')), ('differs', 'outside'));
      final backup = Settings()..fromBackup({'grid.badgeSaved': false, 'settings.version': 3}, add: true);
      expect(backup.s('grid.saved'), 'never');
    });

    test('is understood in a backup and an exported file', () {
      const old = {'theme.animations': false, 'settings.version': 2};
      for (final add in [true, false]) {
        expect((Settings()..fromBackup(old, add: add)).s('theme.motion'), 'off', reason: 'add: $add');
      }
      expect(((Settings()..set('theme.motion', 'on'))..fromBackup(old, add: true)).s('theme.motion'), 'on', reason: 'what is set here stays');
      expect(Settings.isExport(old), isTrue);
      final s = Settings()..import(old);
      expect(s.s('theme.motion'), 'off');
      expect(s.export().keys, isNot(contains('theme.animations')));
    });
  });
}
