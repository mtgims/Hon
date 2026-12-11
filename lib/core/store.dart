import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'telemetry.dart';

/// Debounced, atomic writes (temp file + rename).
class JsonFile {
  final File file;
  Timer? _timer;
  Object? Function()? _pending;
  Future<void> _writing = Future.value();
  final bool persist;

  /// Encoded on another isolate: for big files saved often (extensions.json with every icon, saved
  /// after each install of "Install all"). Its data must be plain JSON values.
  final bool away;
  JsonFile(String path, {this.persist = true, this.away = false}) : file = File(path);

  Future<dynamic> read() => readAs(_same);

  /// Decoded and turned into [parse]'s result on another isolate when the file is big: a large
  /// library or history takes seconds, and the result comes back without a copy. [parse] must
  /// be a top-level or static function.
  Future<T?> readAs<T>(T Function(Object? json) parse) async {
    try {
      if (await file.length() > 1 << 20) {
        final path = file.path;
        return await Isolate.run(() => parse(jsonDecode(File(path).readAsStringSync())));
      }
      return parse(jsonDecode(await file.readAsString()));
    } on FileSystemException {
      return null;
    } on FormatException {
      // Keep the unreadable file so nothing the user made is lost.
      await file.copy('${file.path}.corrupt');
      return null;
    }
  }

  /// A write waits for this first: the work that makes encoding the file cheap (a warm-up after
  /// start). Saving before it was done froze a PC for 895 ms with a big library.
  Future<void>? waitFor;

  void schedule(Object? Function() data) {
    if (!persist) return;
    _pending = data;
    _timer ??= Timer(const Duration(milliseconds: 400), flush);
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final p = _pending;
    _pending = null;
    if (p == null) return _writing;
    return _writing = _writing.catchError((_) {}).then((_) async {
      await file.parent.create(recursive: true);
      if (waitFor case final w?) await w;
      final tmp = File('${file.path}.tmp');
      final data = p();
      final name = file.uri.pathSegments.last;
      final Uint8List bytes;
      if (data is RawJson && data.parts != null) {
        bytes = await Telemetry.span('encode', () => _joinAway(data.parts!), {'src': name});
      } else if (data is RawJson) {
        bytes = data.text.length > 1 << 20
            ? await Telemetry.span('encode', () => _utf8Away(data.text), {'src': name})
            : Telemetry.time('encode', () => utf8.encode(data.text), () => {'src': name});
      } else {
        bytes = away ? await Telemetry.span('encode', () => _encodeAway(data), {'src': name}) : Telemetry.time('encode', () => utf8.encode(jsonEncode(data)), () => {'src': name});
      }
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    });
  }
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
  /// lists them: joining a big library there cost 40 ms per save on a phone.
  const RawJson.parts(List<String> this.parts) : text = '';
}

Object? _same(Object? j) => j;

Future<Uint8List> _utf8Away(String text) => Isolate.run(() => utf8.encode(text));

Future<Uint8List> _joinAway(List<String> parts) => Isolate.run(() => utf8.encode(parts.join()));

Future<Uint8List> _encodeAway(Object? data) => Isolate.run(() => utf8.encode(jsonEncode(data)));
