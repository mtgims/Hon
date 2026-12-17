import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/changelog.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/updates.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/about_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/updates_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/ui/navigation.dart';

class _Target extends UpdateTarget {
  @override
  String? get asset => 'hon-test.bin';
  @override
  Future<String?> blocked() async => null;
  @override
  Future<String?> tidy(String current) async => null;
  @override
  Future<File> downloadFile() async => File('unused');
  @override
  Future<void> prepare(File file, UpdateManifest m) async {}
  @override
  Future<bool> silent() async => true;
  @override
  bool get onClose => true;
  @override
  Future<String?> install({required bool restart}) async => null;
}

Future<void> openUpdates(WidgetTester t, String layout, Size size, {required bool scheduled}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  AppInfo.testValue = AppInfo('1.0.0', Changelog.parse(''));
  addTearDown(() => AppInfo.testValue = null);
  app.settings
    ..set('ui.layout', layout)
    ..set('theme.animations', false)
    ..set('update.mode', 'off')
    ..nav = ['settings', 'library'];
  app.updates = Updater(app.net, app.settings, _Target())
    ..current = '1.0.0'
    ..offer = UpdateManifest('1.1.0', null, [ChangeGroup('Added', ['Something new'])], {
      'hon-test.bin': const UpdateFile('hon-test.bin', '', 1),
    })
    ..phase = UpdatePhase.ready
    ..scheduled = scheduled;
  await t.pumpWidget(const ReaderApp());
  await t.pump();
  openSettings('Hon updates');
  await t.pumpAndSettle();
}

/// The shell starts the updater 3 s after launch; let that run out.
Future<void> finish(WidgetTester t) async {
  await t.pump(const Duration(seconds: 4));
  app.updates.dispose();
}

void main() {
  for (final (layout, size) in [
    ('desktop', const Size(1400, 900)),
    ('desktop', const Size(940, 800)),
    ('desktop', const Size(640, 800)),
    ('touch', const Size(375, 834)),
  ]) {
    testWidgets('$layout ${size.width.toInt()}: the install button replaces Check now, above the changes', (t) async {
      await openUpdates(t, layout, size, scheduled: true);
      expect(find.text('Check now'), findsNothing);
      expect(find.text('Restart now'), findsOneWidget);
      expect(t.getTopLeft(find.text('Restart now')).dy, lessThan(t.getTopLeft(find.text("What's new in 1.1.0")).dy));
      expect(find.text('It will be installed when you close Hon.'), findsOneWidget);
      expect(t.takeException(), isNull);
      await finish(t);
    });
  }

  for (final (layout, size) in [('touch', const Size(375, 834)), ('desktop', const Size(640, 800)), ('desktop', const Size(1400, 900))]) {
    testWidgets('$layout ${size.width.toInt()}: Updates in About opens the Updates page', (t) async {
      await openUpdates(t, layout, size, scheduled: true);
      openSettings('About');
      await t.pumpAndSettle();
      expect(nav.settingsCategory.value, 'About', reason: 'opening a page from inside Settings stays on it');
      await t.tap(find.descendant(of: find.byType(UpdateRow), matching: find.text('Hon updates')));
      await t.pumpAndSettle();
      expect(nav.settingsCategory.value, 'Hon updates');
      expect(find.text('Restart now'), findsOneWidget);
      await finish(t);
    });
  }

  testWidgets('not set up yet: Install and restart on top, Install when I close in the card', (t) async {
    await openUpdates(t, 'desktop', const Size(1400, 900), scheduled: false);
    expect(find.text('Install and restart'), findsOneWidget);
    expect(find.text('Install when I close Hon'), findsOneWidget);
    expect(find.text('Check now'), findsNothing);
    await finish(t);
  });
}
