import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/platform/pick_files.dart';
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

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
      app.cacheDir = p.join(dir.path, 'cache');
      app.persist = true; // the importer writes; settings and history stay in memory
      app.localImport;
      app.persist = false;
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

  void pick(List<String> paths) => testPick = (_) async => (paths: [for (final x in paths) p.join(dir.path, 'mine', x)], temporary: false, skipped: const <String>[]);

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
    expect((args['folder'], args['to']), (true, p.join(dir.path, 'cache', 'import', 'inbox')));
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
}
