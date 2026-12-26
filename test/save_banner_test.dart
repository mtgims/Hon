import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/library_top.dart';
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:hon/core/hon_db.dart';
import 'package:sqlite3/sqlite3.dart';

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
        ..languageAsked = true
        ..adultAsked = true;
      await app.flush();
    });
    await t.pumpWidget(const ReaderApp());
    await t.pump();
  }


  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pump();
  }

  testWidgets('a library that can\'t be saved says why above every page, keeps what you did, and Retry saves it', (t) async {
    await start(t);
    late Database other;
    await t.runAsync(() async {
      other = sqlite3.open(p.join(dir.path, 'hon.db'))..execute('BEGIN EXCLUSIVE');
      app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
      await app.flush();
    });
    await t.pump();
    expect(find.text("Couldn't save your library and history: another program is using it."), findsOneWidget);
    expect(app.shelf.entries.keys, ['site:1'], reason: 'nothing is lost in Hon');

    await t.runAsync(() async => other
      ..execute('COMMIT')
      ..close());
    // Every file Hon saved meanwhile failed too, each with its own Retry.
    for (var i = 0; i < 5 && find.widgetWithText(TextButton, 'Retry').evaluate().isNotEmpty; i++) {
      final failing = app.stores.where((s) => s.$2.error != null).length;
      await t.tap(find.widgetWithText(TextButton, 'Retry').first);
      await until(t, () => app.stores.where((s) => s.$2.error != null).length < failing);
    }
    expect(find.textContaining("Couldn't save"), findsNothing);
    final check = sqlite3.open(p.join(dir.path, 'hon.db'), mode: OpenMode.readOnly);
    addTearDown(check.close);
    expect(check.select('SELECT key FROM titles').map((r) => r['key']), ['site:1']);
  });

  testWidgets('a damaged library opened from its copy is told once', (t) async {
    await start(t, before: () {
      final bak = sqlite3.open(p.join(dir.path, 'hon.db.bak'));
      honSchema.create.forEach(bak.execute);
      bak
        ..execute('PRAGMA user_version = ${honSchema.version}')
        ..close();
      File(p.join(dir.path, 'hon.db')).writeAsStringSync('this is not a database ' * 100);
    });
    expect(find.text("Couldn't read your library and history. Hon opened the copy saved just now and kept the damaged file."), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'OK'));
    await t.pump();
    expect(find.textContaining("Couldn't read"), findsNothing);

    await t.runAsync(() async {
      app = await App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    });
    expect(app.history.db.recovered, isNull, reason: 'the copy put in place reads fine next time');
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

  testWidgets('the Library goes on to the top behind a notice, with its own things below it', (t) async {
    await start(t, secrets: Secrets(Keyring({}, readFails: true), () async => true));
    await t.runAsync(() async => app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1')));
    app.settings.set('ui.layout', 'desktop');
    nav.go('library');
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final notice = find.ancestor(of: find.textContaining("Sign-ins won't be kept"), matching: find.byType(Material)).first;
    final bottom = t.getRect(notice).bottom;
    expect(bottom, greaterThan(40));
    expect(t.getRect(find.byType(LibraryBeside)).top, 0, reason: 'the blurred cover starts at the top');
    final titles = find.text('Work 1');
    expect(titles, findsWidgets);
    for (var i = 0; i < titles.evaluate().length; i++) {
      expect(t.getRect(titles.at(i)).top, greaterThan(bottom));
    }
    final header = find.descendant(of: find.byType(LibraryBeside), matching: find.byType(IconButton)).first;
    final before = t.getRect(header).top;
    expect(before, greaterThanOrEqualTo(bottom));
    app.secrets.dismissProblem();
    await t.pump();
    expect(t.getRect(header).top, lessThan(before), reason: 'the room is given back');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('quitting with something unsaved is held once; quitting again quits', (t) async {
    await start(t);
    late Database other;
    await t.runAsync(() async {
      other = sqlite3.open(p.join(dir.path, 'hon.db'))..execute('BEGIN EXCLUSIVE');
      app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
    });
    final first = await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit());
    await t.pump();
    expect(first, AppExitResponse.cancel);
    expect(find.textContaining("Couldn't save your library"), findsOneWidget);
    final second = await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit());
    expect(second, AppExitResponse.exit);
    await t.runAsync(() async => other
      ..execute('COMMIT')
      ..close());
  });

  testWidgets('quitting with everything saved quits at once', (t) async {
    await start(t);
    await t.runAsync(() async => app.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1')));
    expect(await t.runAsync(() => WidgetsBinding.instance.handleRequestAppExit()), AppExitResponse.exit);
  });
}
