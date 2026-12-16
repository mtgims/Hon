import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/notices.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/update_manifest.dart';
import 'package:hon/core/updates.dart';
import 'package:hon/extensions/update_notices.dart';

class _Target extends UpdateTarget {
  bool closes = true;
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
  bool get onClose => closes;
  @override
  Future<String?> install({required bool restart}) async => null;
}

void main() {
  group('Hon updates', () {
    late Settings settings;
    late _Target target;
    late Updater u;
    late UpdateNotices notices;
    setUp(() {
      settings = Settings()..set('update.mode', 'ask');
      target = _Target();
      u = Updater(Net(), settings, target)
        ..current = '1.0.0'
        ..offer = UpdateManifest('1.1.0', null, const [], const {});
      notices = UpdateNotices(u);
    });
    tearDown(() => u.dispose());

    test('says each thing about a version once', () {
      u.phase = UpdatePhase.available;
      final n = notices.next()!;
      expect((n.message, n.label, n.run), ('Hon 1.1.0 is out', 'See', null));
      expect(notices.next(), isNull);

      u.phase = UpdatePhase.ready;
      expect(notices.next()?.message, 'Hon 1.1.0 is ready', reason: 'something new to say about the same version');
      expect(notices.next(), isNull);
    });

    test('an update ready offers what finishes it', () {
      u.phase = UpdatePhase.ready;
      final restart = notices.next()!;
      expect((restart.label, restart.run != null), ('Restart now', true));

      target.closes = false;
      final install = UpdateNotices(u).next()!;
      expect((install.message, install.label, install.run != null), ('Hon 1.1.0 is ready to install', 'Install', true));

      u.needsPermission = true;
      final allow = UpdateNotices(u).next()!;
      expect((allow.message, allow.run), ('Hon 1.1.0 is ready. Allow it to install updates', null));
    });

    test('says nothing when the update needs nobody', () {
      settings.set('update.mode', 'auto');
      u.phase = UpdatePhase.available;
      expect(notices.next(), isNull);
      u.offer = null;
      expect(notices.next(), isNull);
    });
  });

  group('extension updates', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hon-notices');
      app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    });
    tearDown(() => dir.delete(recursive: true));

    test('names what was updated by itself, once', () {
      final notices = ExtensionUpdateNotices(app.extensions);
      app.extensions.justUpdated = ['MangaDex', 'Comix'];
      final n = notices.next()!;
      expect((n.message, n.label, n.run), ('Updated MangaDex and Comix', 'See', null));
      expect(app.extensions.justUpdated, isEmpty);
      expect(notices.next(), isNull);

      app.extensions.justUpdated = ['A', 'B', 'C', 'D'];
      expect(notices.next()?.message, 'Updated 4 extensions');
    });
  });
}
