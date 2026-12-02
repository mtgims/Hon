import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// JSON file with debounced, atomic writes (temp file + rename).
class JsonFile {
  final File file;
  Timer? _timer;
  Object? Function()? _pending;
  Future<void> _writing = Future.value();
  final bool persist;
  JsonFile(String path, {this.persist = true}) : file = File(path);

  Future<dynamic> read() async {
    try {
      return jsonDecode(await file.readAsString());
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
      await tmp.writeAsString(jsonEncode(p()), flush: true);
      await tmp.rename(file.path);
    });
  }
}
