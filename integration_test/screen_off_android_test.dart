// Downloads go on with Hon in the background and the screen off, longer than Android lets a data
// sync service run. The commands are run by tool/e2e.sh when a test prints "adb shell: …":
//   tool/e2e.sh --android integration_test/screen_off_android_test.dart
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/query.dart' show SearchQuery;
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart' show startHon;
import 'package:hon/platform/extension_home.dart';
import 'package:hon/platform/shared_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import '../test/support/fake_site.dart';

const _hon = 'io.reader.hon.e2e/io.reader.hon.MainActivity';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a download ends with the screen off, past the time Android gives a service', (t) async {
    final site = await FakeSite.start(), dir = await Directory.systemTemp.createTemp('hon_e2e');
    App.testCatalogue = site.catalogueFor;
    final a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), extensionHome: openExtensionHome, storage: sharedStorage());
    await startHon(a);
    await t.pump();
    // Five chapters of four pages: two minutes, with no answer that takes long.
    site
      ..more = 2
      ..pace = const Duration(seconds: 6);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);

    a.settings.set('dl.galleries', 1.0);
    final away = Completer<void>(), back = Completer<void>();
    DateTime? left, ended, returned;
    final life = AppLifecycleListener(onHide: () {
      left ??= DateTime.now();
      if (!away.isCompleted) away.complete();
    }, onResume: () {
      if (left == null || back.isCompleted) return;
      returned = DateTime.now();
      back.complete();
    });
    debugPrint('adb shell: device_config put activity_manager data_sync_fgs_timeout_duration 20000; sleep 8; input keyevent 3; input keyevent 223; sleep 140; '
        'device_config delete activity_manager data_sync_fgs_timeout_duration; input keyevent 224; wm dismiss-keyguard; am start -n $_hon');
    // Android gives a service its limit when it starts, so the shorter one has to be there first.
    // It spares an app for a minute after it was left, and freezes it ten seconds later.
    await Future<void>.delayed(const Duration(seconds: 4));
    [for (final c in garden.chapters) garden.chapterOf(c)].forEach(a.downloads.add);
    a.downloads.addListener(() {
      if (a.downloads.tasks.every((d) => d.status == DlStatus.done)) ended ??= DateTime.now();
    });
    await away.future;
    await back.future;
    expect(returned!.difference(left!), greaterThan(const Duration(seconds: 130)), reason: 'it was away long enough');
    expect(ended, isNotNull, reason: 'it didn\'t end while Hon was away');
    expect(ended!.difference(left!).inSeconds, inInclusiveRange(100, 135));

    life.dispose();
    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
    await site.close();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('Android ending the job that keeps Hon going fails no chapter, and they go on once it starts again', (t) async {
    final site = await FakeSite.start(), dir = await Directory.systemTemp.createTemp('hon_e2e');
    App.testCatalogue = site.catalogueFor;
    final a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), extensionHome: openExtensionHome, storage: sharedStorage());
    await startHon(a);
    await t.pump();
    site.pace = const Duration(seconds: 2);
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);
    a.settings.set('dl.galleries', 1.0);
    var ended = false;
    final failed = <String>{};
    a.downloads.addListener(() {
      if (a.downloads.stopped) ended = true;
      failed.addAll([for (final d in a.downloads.tasks) if (d.status == DlStatus.failed) d.error]);
    });
    [for (final c in garden.chapters) garden.chapterOf(c)].forEach(a.downloads.add);
    // As if the job had run out of its time; Android starts it again by itself.
    debugPrint('adb shell: sleep 3; input keyevent 3; sleep 3; cmd jobscheduler timeout io.reader.hon.e2e 2; sleep 60; am start -n $_hon');
    final end = DateTime.now().add(const Duration(minutes: 2));
    while (a.downloads.tasks.any((d) => d.status != DlStatus.done) && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(failed, isEmpty);
    expect(a.downloads.tasks.map((d) => d.status).toSet(), {DlStatus.done});
    expect(ended, isTrue, reason: 'Hon was told');

    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
    await site.close();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
