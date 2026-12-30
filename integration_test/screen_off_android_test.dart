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
    final a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), storage: sharedStorage());
    await startHon(a);
    await t.pump();
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);

    final hold = site.holdPages = Completer<void>(), away = Completer<void>(), back = Completer<void>();
    DateTime? left, ended, returned;
    final life = AppLifecycleListener(onHide: () {
      left ??= DateTime.now();
      if (!away.isCompleted) away.complete();
    }, onResume: () {
      if (left == null || back.isCompleted) return;
      returned = DateTime.now();
      back.complete();
    });
    a.downloads
      ..add(garden.chapterOf(garden.chapters.first))
      ..addListener(() {
        if (a.downloads.tasks.single.status == DlStatus.done) ended ??= DateTime.now();
      });
    debugPrint('adb shell: device_config put activity_manager data_sync_fgs_timeout_duration 20000; sleep 3; input keyevent 3; input keyevent 223; sleep 90; '
        'device_config delete activity_manager data_sync_fgs_timeout_duration; input keyevent 224; wm dismiss-keyguard; am start -n $_hon');
    await away.future;
    Timer(const Duration(seconds: 60), hold.complete);
    await back.future;
    expect(returned!.difference(left!), greaterThan(const Duration(seconds: 80)), reason: 'it was away long enough');
    expect(ended, isNotNull, reason: 'nothing was downloaded while Hon was away');
    expect(ended!.difference(left!).inSeconds, inInclusiveRange(59, 80));

    life.dispose();
    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
    await site.close();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
