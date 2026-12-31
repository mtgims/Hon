// Automatic downloads wait while Android is on mobile data. The commands are run by tool/e2e.sh when
// a test prints "adb shell: …":
//   tool/e2e.sh --android integration_test/mobile_data_android_test.dart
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('automatic downloads wait on mobile data and go on with Wi-Fi', (t) async {
    final site = await FakeSite.start(), dir = await Directory.systemTemp.createTemp('hon_e2e');
    App.testCatalogue = site.catalogueFor;
    final a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), extensionHome: openExtensionHome, storage: sharedStorage());
    await startHon(a);
    await t.pump();
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);
    final src = a.sources[FakeSite.extensionId]!;
    final garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);

    Future<void> until(String what, bool Function() ok) async {
      for (var i = 0; i < 300 && !ok(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(ok(), isTrue, reason: what);
    }

    addTearDown(() => debugPrint('adb shell: svc wifi enable; svc data enable'));
    debugPrint('adb shell: svc data enable; svc wifi enable');
    await until('Wi-Fi at the start', () => !a.downloads.metered);
    debugPrint('adb shell: svc wifi disable');
    await until('mobile data', () => a.downloads.metered);

    a.downloads.add(garden.chapterOf(garden.chapters.first), auto: true);
    a.downloads.add(garden.chapterOf(garden.chapters.last));
    final [byHon, mine] = a.downloads.tasks;
    await until('the one asked for is done', () => mine.status == DlStatus.done);
    expect(a.downloads.waitsForWifi(byHon), isTrue);
    debugPrint('adb shell: svc wifi enable');
    await until('the automatic one goes on with Wi-Fi', () => byHon.status == DlStatus.done);

    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
    await site.close();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
