import 'dart:async';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/l10n.dart';
import '../core/local_pages.dart';
import '../core/local_import.dart';
import '../core/local_works.dart';
import '../core/work.dart';

const _files = MethodChannel('hon/files');

/// What the system's picker is given, for tests, which have none.
@visibleForTesting
Future<Picked?> Function(bool folder)? testPick;

/// Asks the user for comics: files, or a whole [folder]. Null when they back out. Desktops give
/// paths to read in place, and so does Android for what's on the device once Hon may use all files.
/// Otherwise phones only give a document to read once, so the native side (PickFiles.kt,
/// AppDelegate.swift) copies what Hon can use into [inbox], one file at a time; [onBytes] hears how
/// much, first with 0 once the picker closed. file_selector's own Android picker reads each file
/// whole into memory, and its folders are paths Hon may not open.
Future<Picked?> pickWorks({required bool folder, required Directory Function() inbox, required Stop stop, void Function(int bytes)? onBytes}) async {
  if (testPick case final pick?) return pick(folder);
  if (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS) {
    final paths = folder ? [?await getDirectoryPath()] : [for (final f in await openFiles()) f.path];
    return paths.isEmpty ? null : (paths: paths, skipped: const <String>[]);
  }
  final to = inbox();
  if (await to.exists()) await to.delete(recursive: true);
  await to.create(recursive: true);
  final done = Completer<Map<Object?, Object?>?>();
  AwakeTimer? limit;
  void fail(Object e, [StackTrace? st]) => done.isCompleted ? null : done.completeError(e, st);
  // A cloud drive can take long over a file, but not forever over the next piece of one. iOS says
  // nothing until a file is whole.
  void alive() {
    limit?.cancel();
    limit = Awake.timer(Duration(minutes: defaultTargetPlatform == TargetPlatform.iOS ? 10 : 2), () => fail(TimeoutException(tr('The files stopped arriving'))));
  }

  _files.setMethodCallHandler((c) async {
    if (c.method != 'copied' || done.isCompleted) return;
    alive();
    onBytes?.call((c.arguments as num).toInt());
  });
  final off = stop.onStop(() => fail(Stopped(stop.reason!)));
  unawaited(_files.invokeMapMethod<Object?, Object?>('pick', {
    'folder': folder,
    'to': to.path,
    'take': [for (final e in [...imageExts, ...archiveExts]) e.substring(1)],
    'names': const ['info.json', 'comicinfo.xml', '.incomplete'],
    'report': [for (final e in unsupportedComics) e.substring(1)],
  }).then((v) => done.isCompleted ? null : done.complete(v), onError: fail));
  try {
    final got = await done.future;
    if (got == null) return null;
    List<String> list(String k) => [for (final x in got[k] as List? ?? const []) '$x'];
    return (paths: list('paths'), skipped: list('skipped'));
  } catch (_) {
    unawaited(_files.invokeMethod<void>('stopPick').then((_) {}, onError: (Object _) {}));
    rethrow;
  } finally {
    limit?.cancel();
    off();
    _files.setMethodCallHandler(null);
  }
}
