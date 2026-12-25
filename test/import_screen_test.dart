import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/platform/pick_files.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/kit/kit.dart' show FieldRow;
import 'package:hon/ui/settings_screen.dart' show openSettings;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/fonts.dart';
import 'support/local_files.dart';
import 'support/mihon_file.dart';

void main() {
  late Directory dir;

  // Real files are read and copied between frames.
  Future<void> until(WidgetTester t, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(f, findsWidgets);
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> start(WidgetTester t, {String layout = 'touch'}) async {
    t.view.physicalSize = layout == 'touch' ? const Size(400, 860) : const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hon-import-ui');
      app = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), persist: false);
    });
    addTearDown(() => dir.deleteSync(recursive: true));
    addTearDown(() => testPick = null);
    app.settings
      ..set('ui.layout', layout)
      ..set('theme.animations', false)
      ..languageAsked = true;
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    nav.go('library');
    await t.pumpAndSettle();
  }

  void pick(List<String> paths) => testPick = (_) async => (paths: [for (final x in paths) p.join(dir.path, 'mine', x)], skipped: const <String>[]);

  for (final layout in ['touch', 'desktop']) {
    testWidgets('an empty library offers to import, and what is ticked comes in ($layout)', (t) async {
      await start(t, layout: layout);
      cbz(p.join(dir.path, 'mine', 'Akira.cbz'), pages: 3);
      cbz(p.join(dir.path, 'mine', 'Domu.cbz'));
      pick(['Akira.cbz', 'Domu.cbz']);
      await t.tap(find.text('Import files…'));
      await until(t, find.text('Import 2 titles'));
      expect(find.text('3 pages'), findsOneWidget);
      await t.tap(find.text('Domu'));
      await t.pump();
      await t.tap(find.text('Import 1 title'));
      await until(t, find.text('Imported 1 title'));
      await t.pumpAndSettle();
      expect(find.text('Import files…'), findsNothing);
      expect([for (final e in app.shelf.entries.values) e.gallery.title], ['Akira']);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final layout in ['touch', 'desktop']) {
    testWidgets('a Mihon backup comes in from an empty library, after showing what it holds, and Undo takes it back ($layout)', (t) async {
      await start(t, layout: layout);
      addTearDown(() => testPickFile = null);
      testPickFile = () async => Uint8List.fromList([1, 2, 3, 4]);
      await t.tap(find.text('Import from Mihon…'));
      await t.pumpAndSettle();
      await t.tap(find.text('Choose a backup…'));
      await until(t, find.text("It isn't a Mihon backup"));

      testPickFile = () async => mihonFile([
            mihonTitle('Solo', categories: [0], chapters: [mihonCh(1, read: true, at: 1762000000000), mihonCh(2)]),
            mihonTitle('Tower'),
          ], categories: ['Reading']);
      await t.tap(find.text('Choose a backup…'));
      await until(t, find.text('Seven Scans'));
      expect(find.text("It isn't a Mihon backup"), findsNothing);
      expect(app.shelf.entries, isEmpty);
      await t.tap(find.text('Import 2 titles'));
      await until(t, find.text('Imported 2 titles'));
      expect([for (final e in app.shelf.entries.values) e.gallery.title], ['Solo', 'Tower']);

      await t.tap(find.text('Undo the last import…'));
      await t.pumpAndSettle();
      await until(t, find.text('2 titles leave the library. You can bring it all back in Backup and reset.'));
      await t.tap(find.text('Remove 2 titles'));
      await until(t, find.text('2 titles left the library'));
      expect(app.shelf.entries, isEmpty);
      expect(find.text('Undo the last import…'), findsNothing);

      openSettings('Backup and reset');
      await until(t, find.text('Mihon import'));
      await t.ensureVisible(find.text('Mihon import'));
      await t.pumpAndSettle();
      await t.tap(find.text('Mihon import'));
      await t.pumpAndSettle();
      await t.tap(find.text('Bring back'));
      for (var i = 0; i < 100 && app.shelf.entries.isEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect([for (final e in app.shelf.entries.values) e.gallery.title], ['Solo', 'Tower']);
      await until(t, find.text('2 titles · 1 category'));
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Mihon import'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('one series from numbered titles is offered under the name they share', (t) async {
    await start(t);
    for (final x in ['River Song v01 c001', 'River Song v02 c002', 'Domu']) {
      cbz(p.join(dir.path, 'mine', '$x.cbz'));
    }
    pick(['River Song v01 c001.cbz', 'River Song v02 c002.cbz', 'Domu.cbz']);
    await t.tap(find.text('Import files…'));
    await until(t, find.text('River Song'));
    await t.tap(find.byTooltip('More').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Import as separate titles'));
    await t.pumpAndSettle();
    await t.tap(find.text('Domu'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Make one series…'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'River Song');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('titles made one series, and what failed is shown until it is seen', (t) async {
    await start(t);
    cbz(p.join(dir.path, 'mine', 'Akira.cbz'));
    cbz(p.join(dir.path, 'mine', 'Domu.cbz'));
    pick(['Akira.cbz', 'Domu.cbz']);
    await t.tap(find.text('Import files…'));
    await until(t, find.text('Import 2 titles'));
    await t.tap(find.byTooltip('Make one series…'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Otomo');
    await t.tap(find.text('Create'));
    await t.pumpAndSettle();
    expect(find.text('2 chapters'), findsOneWidget);
    File(p.join(dir.path, 'mine', 'Domu.cbz')).deleteSync();
    await t.tap(find.text('Import 1 title'));
    await until(t, find.text('Done'));
    expect(find.text('Otomo'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(app.library.items, isEmpty);
    await t.tap(find.text("1 title couldn't be imported"));
    await t.pumpAndSettle();
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    expect(find.text("1 title couldn't be imported"), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a phone's picker copies into Hon's cache and says how much; backing out opens nothing", (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await start(t);
    const files = MethodChannel('hon/files');
    final calls = <MethodCall>[];
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, null));
    Object? answer;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (c) async {
      calls.add(c);
      return answer;
    });
    await t.tap(find.text('Import a folder…'));
    for (var i = 0; i < 100 && calls.isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(calls.single.method, 'pick');
    final args = calls.single.arguments as Map;
    expect((args['folder'], args['to']), (true, app.localImport.inbox.path));
    expect(args['take'], containsAll(['jpg', 'png', 'cbz', 'zip']));
    expect(find.text('Import a folder…'), findsOneWidget, reason: 'still the library');

    final copy = p.join(args['to'] as String, 'Akira.cbz');
    cbz(copy);
    answer = {'paths': [copy], 'skipped': ['Old.cbr']};
    // The inbox is emptied first, so the copy is put back as the native side would make it.
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(files, (c) async {
      cbz(copy);
      return answer;
    });
    await t.tap(find.text('Import files…'));
    await until(t, find.text('Akira'));
    expect(find.text("CBR files aren't supported"), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    for (var i = 0; i < 100 && Directory(args['to'] as String).existsSync(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(Directory(args['to'] as String).existsSync(), isFalse, reason: 'nothing came of the copies');
    await t.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Backup and reset says what the library and the settings hold, and follows them', (t) async {
    await start(t, layout: 'touch');
    app.shelf
      ..addCategory('Reading')
      ..addAll([for (var i = 0; i < 3; i++) Gallery(source: 'x', id: '$i', title: 'Title $i')]);
    openSettings('Backup and reset');
    await t.pumpAndSettle();
    expect(find.text('3 titles · 1 category'), findsOneWidget);
    final before = t.widget<Text>(find.textContaining('changed')).data!;
    app.settings.set('reader.background', 'gray');
    await t.pumpAndSettle();
    int count(String s) => int.parse(s.split(' ').first);
    expect(count(t.widget<Text>(find.textContaining('changed')).data!), count(before) + 1);
    for (final name in ['Export library', 'Import library', 'Export settings and filters', 'Import settings and filters']) {
      expect(find.bySemanticsLabel(name), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('Export and Import keep their size when the app is made bigger, and lose their icons instead', (t) async {
    await realFonts(t);
    await start(t, layout: 'touch');
    app.settings.set('theme.font', 'Roboto');
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    openSettings('Backup and reset');
    await t.pumpAndSettle();
    double height() => t.getRect(find.text('Export…').first).height;
    final icon = find.byIcon(Icons.save_alt), normal = height();
    expect(icon, findsNWidgets(2));
    app.settings.set('theme.uiScale', 1.5);
    await t.pumpAndSettle();
    expect(icon, findsNothing);
    expect(height(), closeTo(normal * 1.5, 1));
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('Reset everything can be gone back from in Backup and reset', (t) async {
    await start(t, layout: 'desktop');
    app.settings.set('theme.mode', 'light');
    await t.runAsync(() async => app.shelf.import(await app.shelf.exportJson()));
    openSettings('Backup and reset');
    await t.pumpAndSettle();
    expect(find.text('Earlier versions'), findsNothing);
    await t.ensureVisible(find.text('Reset everything…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Reset everything…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Reset').last);
    await until(t, find.text('Earlier versions'));
    expect(app.settings.isDefault('theme.mode'), isTrue);
    await t.ensureVisible(find.text('Settings and filters').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Settings and filters').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Go back'));
    await t.pumpAndSettle();
    // The settings gone back from are written first, outside the fake clock.
    await t.runAsync(() => app.earlierSettings.file.flush());
    await t.pumpAndSettle();
    expect(app.settings.s('theme.mode'), 'light');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('Import from Mihon is in Backup and reset, and Settings search finds it by name', (t) async {
    await start(t, layout: 'touch');
    openSettings('');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).hitTestable().first, 'mihon');
    await t.pumpAndSettle();
    await t.tap(find.text('Backup and reset').hitTestable().first);
    await t.pumpAndSettle();
    final row = find.widgetWithText(FieldRow, 'Import from Mihon');
    await t.ensureVisible(row);
    await t.pumpAndSettle();
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.text('Choose a backup…'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
