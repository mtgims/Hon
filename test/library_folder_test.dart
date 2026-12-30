import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/ui/library_folder.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/fake_storage.dart';

void main() {
  late FakeStorage phone;
  late Directory dir;

  Future<void> start(WidgetTester t, {bool storage = true, List<String> titles = const []}) async {
    t.view.physicalSize = const Size(375, 834);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hon_folder');
      addTearDown(() => dir.deleteSync(recursive: true));
      phone = FakeStorage(Directory(p.join(dir.path, 'phone'))..createSync());
      app = await App.create(
          dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'app', 'Hon'), secrets: Secrets(null), persist: false, storage: storage ? phone : null);
      for (final x in titles) {
        File(p.join(app.root, x, '001.png'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(x);
      }
      await app.library.scan();
    });
    app.persist = true;
    app.settings
      ..languageAsked = true
      ..adultAsked = true
      ..set('ui.layout', 'touch')
      ..set('theme.motion', 'off')
      ..tabs = [];
    app.settings.nav = ['library', 'history', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
  }

  /// Taps, then lets files and isolates work until [then] shows.
  Future<void> tap(WidgetTester t, String label, {required bool Function() then}) async {
    await t.tap(find.text(label));
    for (var i = 0; i < 200 && !then(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(then(), isTrue, reason: 'after $label');
    await t.pump(const Duration(milliseconds: 500));
  }

  bool shows(String text) => find.text(text).evaluate().isNotEmpty;
  const question = 'Where should Hon keep your library?';

  testWidgets('a new user keeps the library in the Hon folder with one tap', (t) async {
    await start(t);
    expect(find.text(question), findsOneWidget);
    await tap(t, 'Continue', then: () => !shows(question));
    expect(phone.asked, 1);
    expect(app.root, p.join(phone.dir.path, 'Hon'));
    expect(Directory(app.root).existsSync(), isTrue, reason: 'there to be found before the first download');
    expect(app.folder.mustAsk, isFalse);
  });

  testWidgets('without access the library stays inside the app, and Hon says why', (t) async {
    await start(t);
    phone.allows = false;
    await tap(t, 'Continue', then: () => shows('Without access to files, only the folder inside the app works.'));
    expect(app.folder.mustAsk, isTrue);
    await tap(t, 'Continue', then: () => !shows(question));
    expect(app.root, p.join(dir.path, 'app', 'Hon'));
    expect(phone.asked, 1);
    expect(app.folder.mustAsk, isFalse);
  });

  testWidgets('a library from an older version is moved along', (t) async {
    await start(t, titles: ['One', 'Two']);
    await tap(t, 'Continue', then: () => shows('Move titles'));
    expect(find.textContaining('Move 2 titles to '), findsOneWidget);
    await tap(t, 'Move titles', then: () => !shows(question) && app.folder.rest.isEmpty && !shows('Moving your library'));
    expect({for (final i in app.library.items) i.path}, {p.join(app.root, 'One'), p.join(app.root, 'Two')});
    expect(File(p.join(phone.dir.path, 'Hon', 'One', '001.png')).readAsStringSync(), 'One');
    expect(Directory(p.join(dir.path, 'app', 'Hon')).existsSync(), isFalse);
  });

  testWidgets('a move says how many titles are over, in a window that keeps its size', (t) async {
    await start(t, titles: [for (var i = 0; i < 60; i++) 'Title $i']);
    final hold = phone.secondBatch = Completer<void>();
    await tap(t, 'Continue', then: () => shows('Move titles'));
    await tap(t, 'Move titles', then: () => shows('Moving your library'));
    final size = t.getSize(find.byType(AlertDialog).last);
    final some = find.textContaining(RegExp(r'^(10|50) of 60 titles$'));
    for (var i = 0; i < 200 && some.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(some, findsOneWidget);
    expect(t.getSize(find.byType(AlertDialog).last), size);
    hold.complete();
    for (var i = 0; i < 200 && shows('Moving your library'); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(app.folder.rest, isEmpty);
    await t.pumpAndSettle();
  });

  test('the time left of a move follows from what it took so far', () {
    expect(moveLeft(const Duration(minutes: 1), .25), const Duration(minutes: 3));
    expect(moveLeft(const Duration(seconds: 2), .5), isNull, reason: 'too early to tell');
    expect(moveLeft(const Duration(minutes: 1), .01), isNull, reason: 'too little to tell by');
    expect(moveLeft(const Duration(minutes: 1), 1), isNull, reason: 'nothing left');
    expect(timeLeft(const Duration(seconds: 5)), 'about 1 min left');
    expect(timeLeft(const Duration(minutes: 2)), 'about 2 min left');
    expect(timeLeft(const Duration(seconds: 121)), 'about 3 min left');
    expect(timeLeft(const Duration(hours: 2)), 'about 2 h left');
  });

  testWidgets('a folder of their own can be picked', (t) async {
    await start(t);
    phone.picks = p.join(phone.dir.path, 'Manga');
    await tap(t, 'Choose a folder…', then: () => shows(phone.picks!));
    await tap(t, 'Continue', then: () => !shows(question));
    expect(app.root, phone.picks);
  });

  testWidgets('a computer is never asked', (t) async {
    await start(t, storage: false);
    expect(find.text(question), findsNothing);
  });

  testWidgets('access taken away later is told at the start instead of showing an empty library', (t) async {
    await start(t);
    await tap(t, 'Continue', then: () => !shows(question));
    phone
      ..isAllowed = false
      ..allows = true;
    checkLibraryFolder(nav.keys['library']!.currentContext!);
    for (var i = 0; i < 50 && !shows('Library folder'); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text("Hon can't open ${app.root}"), findsOneWidget);
    await tap(t, 'Continue', then: () => !shows('Library folder'));
    expect(phone.asked, 2);
  });

  testWidgets('Settings offers what a stopped move left', (t) async {
    await start(t, titles: ['One']);
    phone.isAllowed = true;
    app.settings.folderAsked = true;
    await t.runAsync(() => app.folder.use(p.join(phone.dir.path, 'Hon'), bring: true));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: OptTile(options.firstWhere((o) => o.key == 'dl.dir')))));
    await t.pump();
    expect(find.text(app.root), findsOneWidget);
    await tap(t, 'Move titles', then: () => app.folder.rest.isEmpty && !shows('Moving your library'));
    expect(app.library.items.single.path, p.join(app.root, 'One'));
  });

  testWidgets('going on with a move from a folder Hon lost access to asks for it first', (t) async {
    await start(t);
    app.settings.folderAsked = true;
    phone.isAllowed = true;
    final shared = p.join(phone.dir.path, 'Hon');
    await t.runAsync(() async {
      await app.folder.use(shared);
      File(p.join(shared, 'One', '001.png'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('one');
      await app.folder.use(app.folder.own, bring: true);
    });
    phone
      ..isAllowed = false
      ..allows = false;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: OptTile(options.firstWhere((o) => o.key == 'dl.dir')))));
    await t.pump();
    await tap(t, 'Move titles', then: () => shows("Couldn't move everything"));
    expect(phone.asked, 1);
    expect(find.text("Hon can't open $shared"), findsOneWidget);
    expect(app.folder.rest, [shared]);

    phone.allows = true;
    await tap(t, 'Try again', then: () => app.folder.rest.isEmpty && !shows('Moving your library'));
    expect(app.library.items.single.path, p.join(app.folder.own, 'One'));
  });
}
