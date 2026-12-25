import 'dart:async';
import 'dart:io';

import 'package:hon/core/library_folder.dart';
import 'package:path/path.dart' as p;

/// A phone's shared storage in a folder of the test's own. Like Android, it opens to Hon only
/// once allowed.
class FakeStorage implements SharedStorage {
  FakeStorage(this.dir, {String? home}) : _home = home ?? p.join(dir.path, 'Hon');
  final String _home;
  final Directory dir;
  var isAllowed = false, allows = true;
  int asked = 0;
  String? picks;

  /// Dating folders, the end of each step of a move, waits for this.
  Completer<void>? holdDates;

  /// Holds up every batch of a move but the first, as a slow card does.
  Completer<void>? secondBatch;
  var _dated = 0;

  @override
  Future<String> home() async => _home;
  @override
  Future<bool> allowed() async => isAllowed;
  @override
  Future<bool> allow() async {
    asked++;
    return isAllowed = isAllowed || allows;
  }

  @override
  Future<String?> pick() async => picks;

  @override
  Future<void> dateFolders(Map<String, DateTime> dates) async {
    if (++_dated > 1) await secondBatch?.future;
    await holdDates?.future;
    for (final MapEntry(:key, :value) in dates.entries) {
      final r = await Process.run('touch', ['-m', '-d', '${value.toUtc().toIso8601String().split('.').first}Z', key]);
      if (r.exitCode != 0) throw StateError('${r.stderr}');
    }
  }
}
