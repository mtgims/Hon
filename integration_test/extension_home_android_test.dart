// On Android extensions run in a second Flutter engine, on threads below the app's:
//   tool/e2e.sh --android integration_test/extension_home_android_test.dart
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/query.dart' show SearchQuery;
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart' show startHon;
import 'package:hon/platform/extension_home.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import '../test/support/fake_site.dart';

/// The nice value of each of the app's threads that run Dart in the background.
List<int> levels() => [
      for (final t in Directory('/proc/self/task').listSync())
        if (_stat(t.path) case final s? when s.contains('(DartWorker)')) int.parse(s.substring(s.lastIndexOf(')') + 2).split(' ')[16]),
    ];

/// Null for a thread that has ended since.
String? _stat(String task) {
  try {
    return File('$task/stat').readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("extensions answer from an engine of their own, on threads below the app's", (t) async {
    final site = await FakeSite.start(), dir = await Directory.systemTemp.createTemp('hon_e2e');
    App.testCatalogue = site.catalogueFor;
    final a = await App.create(
        dataDir: p.join(dir.path, 'data'), libraryDir: p.join(dir.path, 'Library'), secrets: Secrets(null), extensionHome: openExtensionHome);
    await startHon(a);
    await t.pump();
    final repo = await a.extensions.preview(site.repoUrl);
    a.extensions.addRepo(repo);
    await a.extensions.install(repo.extensions.single, repo);

    expect((await a.sources[FakeSite.extensionId]!.search(SearchQuery(text: 'garden'))).items, isNotEmpty);
    final seen = levels();
    debugPrint('threads: $seen');
    expect((await openExtensionHome())!.lost, isFalse);
    expect(seen, contains(5));
    expect(seen.where((n) => n < 0), isNotEmpty, reason: "the app's own keep their priority");

    await t.pumpWidget(const SizedBox());
    await a.flush();
    await a.history.db.close();
    await site.close();
    await dir.delete(recursive: true);
  });
}
