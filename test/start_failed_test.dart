import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/start_failed.dart';
import 'package:material_ui/material_ui.dart' show SizedBox, ValueKey;
import 'package:path/path.dart' as p;

void main() {
  testWidgets('a start that fails says why, copies the details, and tries again', (t) async {
    final dir = Directory.systemTemp.createTempSync('hon_start');
    addTearDown(() => dir.deleteSync(recursive: true));
    // A file where Hon's folder goes: nothing can be written in it.
    final data = p.join(dir.path, 'data'), inTheWay = File(data)..writeAsStringSync('');
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final ready = (await t.runAsync(
        () => App.create(dataDir: p.join(dir.path, 'other'), libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null), persist: false)))!;
    var tries = 0;
    Future<App> make() async {
      tries++;
      if (tries == 3) return ready;
      // What a start without its folder ends in, and at once.
      File(p.join(data, 'hon.db')).writeAsStringSync('');
      throw StateError('unreachable');
    }

    await openHon(make, dataDir: () async => data);
    await t.pump();
    expect(find.text("Hon couldn't start"), findsOneWidget);
    expect(find.textContaining(p.join(data, 'hon.db')), findsOneWidget);
    expect(find.text('Open data folder'), findsOneWidget);
    await t.tap(find.text('Copy details'));
    expect(copied, contains('FileSystemException'));

    await t.tap(find.text('Try again'));
    await t.pump();
    await t.pump();
    expect(tries, 2);
    expect(find.text("Hon couldn't start"), findsOneWidget, reason: 'still in the way');

    inTheWay.deleteSync();
    await t.tap(find.text('Try again'));
    await t.pump();
    await t.pump();
    expect(find.byType(StartFailed), findsNothing);
    expect(find.byType(ReaderApp), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the page fits a small phone with large text, in Spanish too', (t) async {
    t.view.physicalSize = const Size(320, 480);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(() => setLanguage('en'));
    for (final l in ['en', 'es-419']) {
      setLanguage(l);
      await t.pumpWidget(StartFailed(
          key: ValueKey(l), error: const FileSystemException('Cannot open file', '/home/someone/.local/share/io.reader.hon/hon.db', OSError('Permission denied', 13)), details: '', again: () async {}, folder: '/x'));
      await t.pump();
      expect(t.takeException(), isNull, reason: l);
      expect(find.textContaining('Permission denied'), findsOneWidget);
    }
  });

  test('a start whose data folder is in the way fails, and works once it is gone', () async {
    final dir = Directory.systemTemp.createTempSync('hon_start');
    addTearDown(() => dir.deleteSync(recursive: true));
    final data = p.join(dir.path, 'data'), inTheWay = File(data)..writeAsStringSync('');
    Future<App> make() => App.create(dataDir: data, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    await expectLater(make(), throwsA(isA<FileSystemException>()));
    inTheWay.deleteSync();
    final a = await make();
    await a.flush();
    await a.history.db.close();
  });

  test('a start that fails halfway lets go of the database, and works once what stopped it is gone', () async {
    final dir = Directory.systemTemp.createTempSync('hon_start');
    addTearDown(() => dir.deleteSync(recursive: true));
    final data = Directory(p.join(dir.path, 'data'))..createSync();
    final wrong = File(p.join(data.path, 'extensions.json'))..writeAsStringSync('{"themes": 5}');
    Future<App> make() => App.create(dataDir: data.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    await expectLater(make(), throwsA(isA<TypeError>()));
    expect(File(p.join(data.path, 'hon.db')).existsSync(), isTrue, reason: 'it got as far as the database');
    if (Platform.isLinux) {
      final open = [for (final l in Directory('/proc/self/fd').listSync(followLinks: false)) if (l is Link) ?_target(l)];
      expect(open.where((f) => f.contains('${data.path}/hon.db')), isEmpty);
    }
    wrong.deleteSync();
    final a = await make();
    await a.flush();
    await a.history.db.close();
  });
}

String? _target(Link l) {
  try {
    return l.targetSync();
  } on FileSystemException {
    return null;
  }
}
