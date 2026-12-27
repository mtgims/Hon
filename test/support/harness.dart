// The app as main() builds it, on a folder of its own, against a [FakeSite]: for integration
// tests that drive the app's parts without its screens.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/navigation.dart';
import 'package:path/path.dart' as p;

import 'fake_site.dart';

class Harness {
  final FakeSite site;
  final Directory dir;
  final _open = <App>[];
  Harness._(this.site, this.dir);

  /// A site ([on] another device's, or one of its own) and a folder for the test, gone after it.
  static Future<Harness> start({FakeSite? on}) async {
    final h = Harness._(on ?? await FakeSite.start(), await Directory.systemTemp.createTemp('hon_it'));
    addTearDown(h._end);
    return h;
  }

  String get libraryDir => p.join(dir.path, 'Library');

  /// Hon started on this folder, as it starts on a device. Secrets stay in memory.
  Future<App> open({SharedStorage? storage}) async {
    nav = Navigation();
    App.testCatalogue = (net) => site.catalogueFor(net, cache: DayCache(Directory(p.join(dir.path, 'cache', 'catalogue'))));
    final a = await App.create(dataDir: p.join(dir.path, 'data'), libraryDir: libraryDir, secrets: Secrets(null), storage: storage);
    await a.start();
    _open.add(a);
    return a;
  }

  /// Saves everything and lets the database go, as quitting does.
  Future<void> close(App a) async {
    await a.flush();
    await a.history.db.close();
    _open.remove(a);
  }

  Future<Source> install(App a) async {
    final repo = await a.extensions.preview(site.repoUrl);
    expect([for (final e in repo.extensions) e.id], [FakeSite.extensionId]);
    a.extensions.addRepo(repo);
    expect(await a.extensions.install(repo.extensions.single, repo), isTrue);
    return a.sources[FakeSite.extensionId]!;
  }

  /// Every file under the library, relative to it.
  List<String> libraryFiles() {
    final root = Directory(libraryDir);
    if (!root.existsSync()) return const [];
    return [for (final e in root.listSync(recursive: true)) if (e is File) p.relative(e.path, from: root.path)]..sort();
  }

  Future<void> _end() async {
    for (final a in [..._open]) {
      await close(a);
    }
    await site.close();
    await dir.delete(recursive: true);
  }
}

/// Done when every task is done or failed.
Future<void> settled(Downloads d, {Duration within = const Duration(seconds: 60)}) => until(d, () => d.tasks.every((t) => t.status == DlStatus.done || t.status == DlStatus.failed), within: within);

/// Done once [test] holds, checked whenever [l] changes.
Future<void> until(Listenable l, bool Function() test, {Duration within = const Duration(seconds: 60)}) async {
  if (test()) return;
  final done = Completer<void>();
  void check() {
    if (test() && !done.isCompleted) done.complete();
  }

  l.addListener(check);
  try {
    await done.future.timeout(within);
  } finally {
    l.removeListener(check);
  }
}

/// Done once [test] holds, for state nothing announces (what a site was asked).
Future<void> poll(bool Function() test, {Duration within = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(within);
  while (!test()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('Never held', within);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
