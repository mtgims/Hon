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

@visibleForTesting
Future<Uint8List?> Function()? testPickFile;

@visibleForTesting
Future<String?> Function()? testPickFolder;

/// A folder on a computer, or null when the user backs out.
Future<String?> pickFolder() async => testPickFolder == null ? getDirectoryPath() : testPickFolder!();

/// One file the user picks, whole. Null when they back out. Android offers every file, as it knows
/// no type for many (`.tachibk`, `.honx`), and has its own reader: file_selector's reads as many
/// bytes as the file's provider says it has, and Downloads can say 0 of a file another app wrote.
Future<Uint8List?> pickFile({XTypeGroup? type, int maxBytes = 128 << 20}) async {
  if (testPickFile case final pick?) return pick();
  Future<Uint8List> read(int length, Future<Uint8List> Function() bytes) => length > maxBytes ? throw FormatException(tr('The file is too large')) : bytes();
  if (defaultTargetPlatform != TargetPlatform.android) {
    final f = await openFile(acceptedTypeGroups: [?type]);
    return f == null ? null : read(await f.length(), f.readAsBytes);
  }
  final to = await Directory.systemTemp.createTemp('pick');
  try {
    final got = await _pick({'one': true, 'max': maxBytes, 'to': to.path}, Stop());
    final path = (got?['paths'] as List?)?.firstOrNull;
    if (path == null) return null;
    final f = File('$path');
    return await read(await f.length(), f.readAsBytes);
  } on PlatformException catch (e) {
    throw e.code == 'tooLarge' ? FormatException(tr('The file is too large')) : FileSystemException(e.message ?? '');
  } finally {
    await to.delete(recursive: true);
  }
}

/// Asks the user for comics: files, or a whole [folder]. Null when they back out. Desktops give
/// paths to read in place, and so does Android for what's on the device once Hon may use all files.
/// Otherwise phones only give a document to read once, so the native side (PickFiles.kt,
/// AppDelegate.swift) copies what Hon can use into [inbox], one file at a time; [onBytes] hears how
/// much, first with 0 once the picker closed. [onPlace] hears where a folder really is, before that,
/// when it can be read there: on Android only once Hon may use all files. file_selector's own Android picker reads each file
/// whole into memory, and its folders are paths Hon may not open.
Future<Picked?> pickWorks({required bool folder, required Directory Function() inbox, required Stop stop, void Function(int bytes)? onBytes, void Function(String path)? onPlace}) async {
  if (testPick case final pick?) {
    final picked = await pick(folder);
    if (folder && picked != null) onPlace?.call(picked.paths.single);
    return picked;
  }
  if (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS) {
    final paths = folder ? [?await getDirectoryPath()] : [for (final f in await openFiles()) f.path];
    if (folder && paths.isNotEmpty) onPlace?.call(paths.single);
    return paths.isEmpty ? null : (paths: paths, skipped: const <String>[]);
  }
  final to = inbox();
  if (await to.exists()) await to.delete(recursive: true);
  await to.create(recursive: true);
  final got = await _pick({
    'folder': folder,
    'to': to.path,
    'take': [for (final e in [...imageExts, ...archiveExts]) e.substring(1)],
    'names': const ['info.json', 'comicinfo.xml', '.incomplete'],
    'report': [for (final e in unsupportedComics) e.substring(1)],
  }, stop, onBytes, onPlace);
  if (got == null) return null;
  List<String> list(String k) => [for (final x in got[k] as List? ?? const []) '$x'];
  return (paths: list('paths'), skipped: list('skipped'));
}

/// The native picker's answer; null when they back out.
Future<Map<Object?, Object?>?> _pick(Map<String, Object?> what, Stop stop, [void Function(int bytes)? onBytes, void Function(String path)? onPlace]) async {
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
    if (done.isCompleted) return;
    if (c.method == 'place') return onPlace?.call(c.arguments as String);
    if (c.method != 'copied') return;
    alive();
    onBytes?.call((c.arguments as num).toInt());
  });
  final off = stop.onStop(() => fail(Stopped(stop.reason!)));
  unawaited(_files.invokeMapMethod<Object?, Object?>('pick', what).then((v) => done.isCompleted ? null : done.complete(v), onError: fail));
  try {
    return await done.future;
  } catch (_) {
    unawaited(_files.invokeMethod<void>('stopPick').then((_) {}, onError: (Object _) {}));
    rethrow;
  } finally {
    limit?.cancel();
    off();
    _files.setMethodCallHandler(null);
  }
}
