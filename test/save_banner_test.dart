import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'secrets_test.dart' show Keyring;

// Hon's own files on a real disk, so the app here writes for real: every file operation runs
// in runAsync, outside the test's fake clock.

void main() {
  late Directory dir;

  Future<void> start(WidgetTester t, {void Function()? before, Secrets? secrets}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hon-banner');
      addTearDown(() async {
        await Process.run('chmod', ['-R', 'u+w', dir.path]);
        await dir.delete(recursive: true);
      });
      before?.call();
      app = await App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: secrets ?? Secrets(null));
      app.settings
        ..set('theme.animations', false)
        ..languageAsked = true;
      await app.flush();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
  }

  Future<void> readOnly(WidgetTester t, bool on) => t.runAsync(() => Process.run('chmod', [on ? '555' : '755', dir.path]));

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pump();
  }

  testWidgets('a library that can\'t be saved says why above every page, keeps what you did, and Retry saves it', (t) async {
    await start(t);
    await readOnly(t, true);
    await t.runAsync(() async {
      app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
      await app.flush();
    });
    await t.pump();
    expect(find.text("Couldn't save your library: Hon isn't allowed to write there."), findsOneWidget);
    expect(app.shelf.entries.keys, ['site:1'], reason: 'nothing is lost in Hon');

    await readOnly(t, false);
    // Every file Hon saved meanwhile failed too, each with its own Retry.
    for (var i = 0; i < 5 && find.widgetWithText(TextButton, 'Retry').evaluate().isNotEmpty; i++) {
      final failing = app.stores.where((s) => s.$2.error != null).length;
      await t.tap(find.widgetWithText(TextButton, 'Retry').first);
      await until(t, () => app.stores.where((s) => s.$2.error != null).length < failing);
    }
    expect(find.textContaining("Couldn't save"), findsNothing);
    expect(File(p.join(dir.path, 'library.json')).readAsStringSync(), contains('site'));
  }, skip: Platform.isWindows);

  testWidgets('a damaged library opened from its copy is told once', (t) async {
    await start(t, before: () {
      File(p.join(dir.path, 'library.json')).writeAsStringSync('{"entries": [');
      File(p.join(dir.path, 'library.json.bak')).writeAsStringSync('{"entries": []}');
    });
    expect(find.text("Couldn't read your library. Hon opened the copy saved just now and kept the damaged file."), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'OK'));
    await t.pump();
    expect(find.textContaining("Couldn't read"), findsNothing);

    await t.runAsync(() async {
      app = await App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    });
    expect(app.shelf.file!.recovered, isNull, reason: 'the copy put in place reads fine next time');
    await t.pump(const Duration(seconds: 1)); // a save the shell scheduled
  });

  testWidgets('sign-ins the keyring can\'t keep are told once', (t) async {
    await start(t, secrets: Secrets(Keyring({}, readFails: true), () async => true));
    expect(find.textContaining("Sign-ins won't be kept after Hon closes"), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'OK'));
    await t.pump();
    expect(find.textContaining('Sign-ins'), findsNothing);
    await t.pump(const Duration(seconds: 1)); // a save the shell scheduled
  });

  testWidgets('quitting with something unsaved is held once; quitting again quits', (t) async {
    await start(t);
    await readOnly(t, true);
    await t.runAsync(() async => app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1')));
    final first = await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit());
    await t.pump();
    expect(first, AppExitResponse.cancel);
    expect(find.textContaining("Couldn't save your library"), findsOneWidget);
    final second = await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit());
    expect(second, AppExitResponse.exit);
    await readOnly(t, false);
  }, skip: Platform.isWindows);

  testWidgets('quitting with everything saved quits at once', (t) async {
    await start(t);
    await t.runAsync(() async => app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1')));
    expect(await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit()), AppExitResponse.exit);
  });
}
