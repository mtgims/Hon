import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import 'l10n.dart';
import 'telemetry.dart';

/// What became of a file that couldn't be read as it was: [copyFrom] is when the `.bak` that
/// replaced it was saved (null: none could be used, so it starts empty); [keptAs] is where the
/// file was moved.
typedef Recovery = ({DateTime? copyFrom, String keptAs});

/// Debounced, atomic writes (temp file + rename) that never overwrite what couldn't be read.
///
/// A file that reads but doesn't decode, or whose parse throws, is damaged: it's moved to
/// `<name>.damaged-<time>` and the `.bak` taken before the first write of the last run is used
/// instead, if that one reads. A file that's there but can't be opened (permissions, I/O) is left
/// alone and never saved over in this run. A failed write keeps the data to write, says why in
/// [error], and tries again by itself.
class JsonFile extends ChangeNotifier {
  final File file;
  Timer? _timer;
  Object? Function()? _pending;
  Future<void> _writing = Future.value();
  final bool persist;

  /// Encoded on another isolate: for big files saved often (extensions.json with every icon, saved
  /// after each install of "Install all"). Its data must be plain JSON values.
  final bool away;
  JsonFile(String path, {this.persist = true, this.away = false, this.retryAfter = const [
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ]}) : file = File(path);

  /// How long a failed write waits before it tries again, one after another; the last repeats.
  final List<Duration> retryAfter;

  /// Why the last write failed, in words for the user; null once one works.
  String? error;

  /// When the last write worked.
  DateTime? savedAt;

  /// Set when the file couldn't be opened: why, in words for the user. Nothing is written then.
  String? unreadable;

  /// Set when a damaged file was set aside, until [dismissRecovery].
  Recovery? recovered;

  void dismissRecovery() {
    recovered = null;
    notifyListeners();
  }

  // A file read as it was is copied to `.bak` before this run first writes over it.
  bool _readOk = false, _backedUp = false;

  File get _bak => File('${file.path}.bak');

  Future<dynamic> read() => readAs(_same);

  /// Decoded and turned into [parse]'s result on another isolate when the file is big: a large
  /// library or history takes seconds, and the result comes back without a copy. [parse] must
  /// be a top-level or static function, and throw when the JSON isn't what it expects. Null when
  /// there's no file, it can't be opened, or it was damaged and no copy could stand in for it.
  Future<T?> readAs<T>(T Function(Object? json) parse) async {
    final r = await _decode(file, parse);
    switch (r) {
      case _Read(:final value):
        _readOk = true;
        return value;
      case _Missing():
        return null;
      case _Unreadable(:final why):
        unreadable = why;
        notifyListeners();
        return null;
      case _Damaged():
    }
    final keptAs = '${file.path}.damaged-${_stamp(DateTime.now())}';
    try {
      await file.rename(keptAs);
    } on FileSystemException catch (e) {
      // It stays where it is and nothing writes over it.
      unreadable = describeFileError(e);
      notifyListeners();
      return null;
    }
    DateTime? copyFrom;
    T? value;
    if (await _decode(_bak, parse) case _Read(value: final v)) {
      try {
        copyFrom = await _bak.lastModified();
        await _bak.copy(file.path);
        value = v;
        _readOk = true;
      } on FileSystemException {
        copyFrom = null;
      }
    }
    recovered = (copyFrom: copyFrom, keptAs: keptAs);
    notifyListeners();
    return value;
  }

  /// A write waits for this first: the work that makes encoding the file cheap (a warm-up after
  /// start), or a big file would be encoded on the UI thread.
  Future<void>? waitFor;

  /// Written [after] this, or sooner if a write is already due sooner. Leaving the app saves
  /// at once ([App.flush]), so a long wait only risks what a crash takes.
  void schedule(Object? Function() data, {Duration after = const Duration(milliseconds: 400)}) {
    if (!persist) return;
    _pending = data;
    if (unreadable != null) return;
    if (_timer != null && after >= _after) return;
    _timer?.cancel();
    _after = after;
    _timer = Timer(after, _auto);
  }

  Duration _after = Duration.zero;

  // Its failure is in [error] and tried again; nobody waits on a timer.
  void _auto() => unawaited(flush().then((_) {}, onError: (Object _) {}));

  /// Whether something waits to be written that couldn't be.
  bool get unsaved => _pending != null && (error != null || unreadable != null);

  /// Throws when the write fails; [error] says why until one works.
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final p = _pending;
    if (p == null || unreadable != null) return _writing;
    _pending = null;
    return _writing = _writing.then((_) {}, onError: (Object _) {}).then((_) => _write(p));
  }

  /// Now, instead of waiting for the next try.
  Future<void> retry() {
    _retry?.cancel();
    _retry = null;
    return flush();
  }

  Timer? _retry;
  int _failures = 0;

  /// For screenshots of what the user sees.
  @visibleForTesting
  void show({String? error, String? unreadable, Recovery? recovered}) {
    this.error = error;
    this.unreadable = unreadable;
    this.recovered = recovered;
    notifyListeners();
  }

  Future<void> _write(Object? Function() p) async {
    final tmp = File('${file.path}.tmp');
    try {
      await file.parent.create(recursive: true);
      if (waitFor case final w?) await w;
      if (_readOk && !_backedUp) {
        final next = File('${_bak.path}.tmp');
        await file.copy(next.path);
        await next.rename(_bak.path);
        _backedUp = true;
      }
      final data = p();
      final name = file.uri.pathSegments.last;
      final Object? payload = switch (data) {
        RawJson(:final parts?) => parts,
        RawJson(:final text) => text,
        _ => data,
      };
      if (data is RawJson && (data.parts != null || data.text.length > 1 << 20) || data is! RawJson && away) {
        final path = tmp.path;
        await Telemetry.span('encode', () => Isolate.run(() => _writeInChunks(path, payload)), {'src': name});
      } else {
        final bytes = Telemetry.time('encode', () => utf8.encode(payload is String ? payload : jsonEncode(payload)), () => {'src': name});
        await tmp.writeAsBytes(bytes, flush: true);
      }
      await tmp.rename(file.path);
    } catch (e) {
      // The disk, or data that can't be encoded (or the memory to encode it): either way it's
      // kept, shown and tried again.
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Not there, or as stuck as the write was.
      }
      // Newer data scheduled meanwhile wins; this one is only kept when there's none.
      _pending ??= p;
      error = e is FileSystemException ? describeFileError(e) : '$e';
      _retry?.cancel();
      _retry = Timer(retryAfter[_failures.clamp(0, retryAfter.length - 1)], _auto);
      _failures++;
      notifyListeners();
      rethrow;
    }
    _retry?.cancel();
    _retry = null;
    _failures = 0;
    savedAt = DateTime.now();
    if (error != null) {
      error = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _retry?.cancel();
    super.dispose();
  }
}

sealed class _Result<T> {}

class _Read<T> extends _Result<T> {
  final T? value;
  _Read(this.value);
}

class _Missing<T> extends _Result<T> {}

class _Unreadable<T> extends _Result<T> {
  final String why;
  _Unreadable(this.why);
}

class _Damaged<T> extends _Result<T> {}

Future<_Result<T>> _decode<T>(File f, T Function(Object? json) parse) async {
  try {
    if (await f.length() > 1 << 20) {
      final path = f.path;
      return _Read(await Isolate.run(() => parse(jsonDecode(File(path).readAsStringSync()))));
    }
    return _Read(parse(jsonDecode(await f.readAsString())));
  } on PathNotFoundException {
    return _Missing();
  } on FileSystemException catch (e) {
    return _Unreadable(describeFileError(e, reading: true));
  } catch (_) {
    // Not JSON, or not what [parse] expects of it.
    return _Damaged();
  }
}

String _stamp(DateTime t) {
  String two(int n) => '$n'.padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// Why a file couldn't be read or written, as a user would say it.
String describeFileError(FileSystemException e, {bool reading = false}) {
  final code = e.osError?.errorCode;
  final denied = reading ? tr("Hon isn't allowed to read it") : tr("Hon isn't allowed to write there");
  if (Platform.isWindows) {
    // ERROR_ACCESS_DENIED, ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL, ERROR_WRITE_PROTECT
    if (code == 5) return denied;
    if (code == 39 || code == 112) return tr('the disk is full');
    if (code == 19) return tr('the folder is read-only');
  } else {
    // EPERM, EACCES, ENOSPC, EROFS (the same numbers on Linux, Android, macOS and iOS)
    if (code == 1 || code == 13) return denied;
    if (code == 28) return tr('the disk is full');
    if (code == 30) return tr('the folder is read-only');
  }
  final os = e.osError?.message.trim() ?? '';
  return os.isNotEmpty ? os : e.message;
}

/// Runs [f] over [items] a couple of milliseconds at a time with a frame between, for work that
/// may wait but shouldn't hold the UI thread.
Future<void> inSlices<T>(List<T> items, void Function(T) f) async {
  final sw = Stopwatch()..start();
  for (final it in items) {
    f(it);
    if (sw.elapsedMicroseconds > 2000) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
      sw.reset();
    }
  }
}

/// Already encoded, for files that keep each part's JSON between saves.
class RawJson {
  final String text;
  final List<String>? parts;
  const RawJson(this.text) : parts = null;

  /// Joined and encoded on an isolate. Strings reach it without a copy, so the UI thread only
  /// lists them.
  const RawJson.parts(List<String> this.parts) : text = '';
}

Object? _same(Object? j) => j;

// Big files are written a piece at a time, never as one string or one byte array: allocating
// tens of megabytes at once makes the collector stop every isolate, the UI one included.
void _writeInChunks(String path, Object? data) {
  final f = File(path).openSync(mode: FileMode.write);
  try {
    final out = _ChunkSink(f);
    switch (data) {
      case List<String> parts:
        final utf = utf8.encoder.startChunkedConversion(out);
        for (final p in parts) {
          utf.add(p);
        }
        utf.close();
      case String text:
        final utf = utf8.encoder.startChunkedConversion(out);
        for (var i = 0; i < text.length; i += _ChunkSink.size) {
          utf.addSlice(text, i, min(i + _ChunkSink.size, text.length), false);
        }
        utf.close();
      default:
        JsonUtf8Encoder(null, null, _ChunkSink.size).startChunkedConversion(out)
          ..add(data)
          ..close();
    }
    f.flushSync();
  } finally {
    f.closeSync();
  }
}

class _ChunkSink implements Sink<List<int>> {
  static const size = 1 << 16;
  final RandomAccessFile f;
  final _buf = BytesBuilder(copy: false);
  _ChunkSink(this.f);

  @override
  void add(List<int> bytes) {
    _buf.add(bytes);
    if (_buf.length >= size) f.writeFromSync(_buf.takeBytes());
  }

  @override
  void close() => f.writeFromSync(_buf.takeBytes());
}
