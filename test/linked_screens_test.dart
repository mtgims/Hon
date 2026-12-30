import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/linked_folders.dart' show Missing;
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/platform/pick_files.dart';
import 'package:hon/ui/gallery_card.dart' show openReader;
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/reader_screen.dart' show ReaderScreen;
import 'package:hon/ui/settings_screen.dart' show openSettings;
import 'package:hon/ui/shell.dart' show Shell;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/fake_storage.dart';
import 'support/local_files.dart';

void main() {
  late Directory dir;
  String at(String path) => p.join(dir.path, 'Manga', path);
  List<String> titles() => [for (final e in app.shelf.entries.values) e.gallery.title]..sort();

  // Real files are read between frames.
  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
    await t.pump(const Duration(milliseconds: 400));
  }

  // A search's spinner never settles.
  Future<void> still(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(seconds: 1));
  }

  Future<void> see(WidgetTester t, String text) => until(t, () => find.textContaining(text).evaluate().isNotEmpty);

  Future<void> start(WidgetTester t, String layout, {SharedStorage? storage}) async {
    t.view.physicalSize = layout == 'touch' ? const Size(400, 860) : const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hon-linked-ui');
      app = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'app', 'Library'), secrets: Secrets(null), persist: false, storage: storage);
    });
    addTearDown(() => dir.deleteSync(recursive: true));
    addTearDown(() => testPick = null);
    app.settings
      ..set('ui.layout', layout)
      ..set('theme.motion', 'off')
      ..languageAsked = true;
    for (var i = 1; i <= 3; i++) {
      cbz(at('Rain/Rain $i.cbz'), pages: 2);
      cbz(at('Snow/Snow $i.cbz'));
    }
    cbz(at('Akira.cbz'), pages: 4);
    testPick = (_) async => (paths: [p.join(dir.path, 'Manga')], skipped: const <String>[]);
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    nav.go('library');
    await t.pumpAndSettle();
  }

  /// As Hon quits: what it still writes in its folder is written before that is deleted.
  Future<void> end(WidgetTester t) async {
    await until(t, () => !app.linked.folders.any(app.linked.checking));
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
    var written = false;
    unawaited(app.flush().then((_) => written = true));
    await until(t, () => written);
  }

  Future<void> leaveInPlace(WidgetTester t) async {
    await t.tap(find.text('Import a folder…'));
    await see(t, 'Copy to the library');
    await t.tap(find.text('Copy to the library'));
    await still(t);
    await t.tap(find.text('Leave where they are'));
    await see(t, 'Add 3 titles');
  }

  for (final layout in ['touch', 'desktop']) {
    testWidgets('a folder read in place: added, read, unplugged, back and dropped ($layout)', (t) async {
      await start(t, layout);
      final before = listing(at(''));
      await leaveInPlace(t);
      await t.tap(find.text('Snow'));
      await t.pump();
      await t.tap(find.text('Add 2 titles'));
      await see(t, 'Added 2 titles');
      await until(t, () => titles().length == 2 && !app.linked.checking(app.linked.folders.single));
      expect(titles(), ['Akira', 'Rain']);
      expect(Directory(p.join(dir.path, 'app', 'Library')).existsSync() ? Directory(p.join(dir.path, 'app', 'Library')).listSync(recursive: true).whereType<File>() : const <File>[], isEmpty);

      await t.tap(find.text('Rain').last);
      await see(t, '3 chapters');
      expect(find.byTooltip('Saved'), findsNothing);
      await see(t, 'Chapter 3');

      Directory(at('')).renameSync(p.join(dir.path, 'away'));
      await t.runAsync(app.linked.look);
      await see(t, 'Not connected: ${p.join(dir.path, 'Manga')}');
      await see(t, 'Chapter 3');

      Directory(p.join(dir.path, 'away')).renameSync(p.join(dir.path, 'Manga'));
      await t.runAsync(app.linked.look);
      await until(t, () => find.textContaining('Not connected').evaluate().isEmpty && !app.linked.checking(app.linked.folders.single));

      openSettings('Downloads');
      await see(t, '2 titles · ');
      await t.ensureVisible(find.text('Manga'));
      await t.pumpAndSettle();
      await t.tap(find.text('Manga'));
      await t.pumpAndSettle();
      await t.tap(find.text('Stop reading this folder…'));
      await t.pumpAndSettle();
      await t.tap(find.text('Stop reading'));
      await until(t, () => app.linked.folders.isEmpty && titles().isEmpty);
      expect(listing(at('')), before);
      await end(t);
    });
  }

  // Hon looks for the drive when it gets focus: here it went after that, so only opening finds out.
  for (final layout in ['touch', 'desktop']) {
    testWidgets('unplugged, the reader says so, before a chapter and in it ($layout)', (t) async {
      await start(t, layout);
      await leaveInPlace(t);
      await t.tap(find.text('Add 3 titles'));
      await until(t, () => titles().length == 3 && !app.linked.checking(app.linked.folders.single));
      final away = p.join(dir.path, 'away'), said = 'Not connected: ${p.join(dir.path, 'Manga')}';
      final akira = app.shelf.entries.values.firstWhere((e) => e.gallery.title == 'Akira').gallery;
      Directory(at('')).renameSync(away);
      // More pages than the reader loads ahead.
      cbz(p.join(away, 'Akira.cbz'), pages: 40);
      unawaited(openReader(t.element(find.byType(Shell)), akira, item: app.library.byKey[akira.key]));
      await still(t);
      await see(t, 'Not connected');
      expect(find.text(said), findsOneWidget);
      expect(app.linked.missing(akira.seriesKey), Missing.folder);

      Directory(away).renameSync(at(''));
      await t.tap(find.text('Retry'));
      await until(t, () => find.byType(ReaderScreen).evaluate().isNotEmpty);
      await t.runAsync(app.linked.look);
      expect(app.linked.missing(akira.seriesKey), isNull);
      Directory(at('')).renameSync(away);
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await see(t, 'Page 40: ');
      await see(t, 'Page 40: $said');
      expect(app.linked.missing(akira.seriesKey), Missing.folder);
      await end(t);
    });
  }

  // As PickFiles.kt does without access to all files: it says where the folder is, then copies it.
  testWidgets('a phone asks for access to leave a folder in place, and stops copying it', (t) async {
    final storage = FakeStorage(Directory.systemTemp)..allows = false;
    await start(t, 'touch', storage: storage);
    app.folder.answered();
    testPick = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const files = MethodChannel('hon/files');
    final messenger = t.binding.defaultBinaryMessenger, copied = Completer<Object?>(), asked = <String>[];
    Future<void> say(String what, Object with_) => messenger.handlePlatformMessage('hon/files', const StandardMethodCodec().encodeMethodCall(MethodCall(what, with_)), (_) {});
    messenger.setMockMethodCallHandler(files, (c) async {
      asked.add(c.method);
      if (c.method != 'pick') return null;
      await say('place', p.join(dir.path, 'Manga'));
      await say('copied', 0);
      return copied.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));

    await t.tap(find.text('Import a folder…'));
    await see(t, 'Copy to the library');
    await t.tap(find.text('Copy to the library'));
    await still(t);
    await t.tap(find.text('Leave where they are'));
    await see(t, 'Without access to files, Hon can only copy them.');
    expect(storage.asked, 1);
    expect(asked, ['pick']);
    expect(find.text('Copy to the library'), findsOneWidget);

    storage.allows = true;
    await until(t, () => find.textContaining('Without access').evaluate().isEmpty);
    await t.tap(find.text('Copy to the library'));
    await still(t);
    await t.tap(find.text('Leave where they are'));
    await see(t, 'Add 3 titles');
    expect(asked, ['pick', 'stopPick']);
    copied.complete({'paths': [p.join(dir.path, 'copied')], 'skipped': <String>[]});
    await t.tap(find.text('Add 3 titles'));
    await until(t, () => titles().length == 3 && !app.linked.checking(app.linked.folders.single));
    expect(app.linked.folders.single.path, p.join(dir.path, 'Manga'));

    // Taken away in the system's settings: nothing counts as gone.
    storage.isAllowed = false;
    final akira = app.shelf.entries.values.firstWhere((e) => e.gallery.title == 'Akira').gallery;
    unawaited(app.rescan());
    await until(t, () => app.linked.missing(akira.seriesKey) == Missing.folder);
    expect('${app.linked.whyAway(app.linked.folders.single)}', "Hon can't open ${p.join(dir.path, 'Manga')}");
    openSettings('Downloads');
    await see(t, 'No access · ');
    await t.ensureVisible(find.text('Manga'));
    await t.pumpAndSettle();
    await t.tap(find.text('Manga'));
    await t.pumpAndSettle();
    await t.tap(find.text('Check now'));
    await see(t, '3 titles · ');
    expect((storage.asked, app.linked.missing(akira.seriesKey)), (3, null));
    debugDefaultTargetPlatformOverride = null;
    await end(t);
  });

  testWidgets('one can go back to copying, with nothing linked', (t) async {
    await start(t, 'desktop');
    await leaveInPlace(t);
    await t.tap(find.text('Leave where they are'));
    await still(t);
    await t.tap(find.text('Copy to the library'));
    await see(t, 'Import 3 titles');
    expect(app.linked.folders, isEmpty);
    await end(t);
  });

  testWidgets('imported again, a title taken out is there unticked', (t) async {
    await start(t, 'desktop');
    await leaveInPlace(t);
    await t.tap(find.text('Add 3 titles'));
    await until(t, () => titles().length == 3 && !app.linked.checking(app.linked.folders.single));
    app.shelf.remove(app.shelf.entries.values.firstWhere((e) => e.gallery.title == 'Rain').key);
    await t.pumpAndSettle();
    nav.go('library');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('More').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Import a folder…'));
    await see(t, 'Copy to the library');
    await t.tap(find.text('Copy to the library'));
    await still(t);
    await t.tap(find.text('Leave where they are'));
    await see(t, 'Rain');
    await see(t, 'Add 0 titles');
    expect(find.text('Already in the library'), findsNWidgets(2));
    await t.tap(find.text('Rain'));
    await t.pump();
    await t.tap(find.text('Add 1 title'));
    await until(t, () => titles().length == 3 && !app.linked.checking(app.linked.folders.single));
    await end(t);
  });
}
