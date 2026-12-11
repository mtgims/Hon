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
      final tmp = File('${file.path}.tmp');
      final data = p();
      final name = file.uri.pathSegments.last;
      final bytes = data is RawJson
          ? data.text.length > 1 << 20
              ? await Telemetry.span('encode', () => _utf8Away(data.text), {'src': name})
              : Telemetry.time('encode', () => utf8.encode(data.text), () => {'src': name})
          : away ? await Telemetry.span('encode', () => _encodeAway(data), {'src': name}) : Telemetry.time('encode', () => utf8.encode(jsonEncode(data)), () => {'src': name});
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    });
  }
}

/// Already encoded, for files that keep each part's JSON between saves.
class RawJson {
  final String text;
  const RawJson(this.text);
}

Object? _same(Object? j) => j;

Future<Uint8List> _utf8Away(String text) => Isolate.run(() => utf8.encode(text));

Future<Uint8List> _encodeAway(Object? data) => Isolate.run(() => utf8.encode(jsonEncode(data)));
