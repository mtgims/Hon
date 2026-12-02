import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Where `host.storage` keeps each extension's values (JSON), across restarts of the app.
/// Not for secrets: those belong in password settings.
abstract class ExtensionStorage {
  /// Bytes of JSON one extension may keep.
  int get maxBytes;

  Future<Map<String, Object?>> read(String extensionId);

  /// Replaces what [extensionId] keeps.
  Future<void> write(String extensionId, Map<String, Object?> values);
}

class MemoryStorage implements ExtensionStorage {
  @override
  final int maxBytes;
  final _m = <String, Map<String, Object?>>{};
  MemoryStorage({this.maxBytes = 5 << 20});

  @override
  Future<Map<String, Object?>> read(String extensionId) async => {...?_m[extensionId]};

  @override
  Future<void> write(String extensionId, Map<String, Object?> values) async =>
      values.isEmpty ? _m.remove(extensionId) : _m[extensionId] = {...values};
}

/// One JSON file per extension in [dir], written shortly after each change (and on [flush]),
/// through a temporary file so a crash never leaves half of one.
class FileStorage implements ExtensionStorage {
  final Directory dir;
  @override
  final int maxBytes;
  final Duration delay;
  final _pending = <String, Map<String, Object?>>{};
  final _timers = <String, Timer>{};
  final _writing = <String, Future<void>>{};

  FileStorage(this.dir, {this.maxBytes = 5 << 20, this.delay = const Duration(milliseconds: 300)});

  File _file(String id) => File('${dir.path}${Platform.pathSeparator}$id.json');

  @override
  Future<Map<String, Object?>> read(String extensionId) async {
    final pending = _pending[extensionId];
    if (pending != null) return {...pending};
    await _writing[extensionId];
    try {
      final j = jsonDecode(await _file(extensionId).readAsString());
      return j is Map ? j.cast<String, Object?>() : {};
    } on PathNotFoundException {
      return {};
    } on FormatException {
      return {};
    }
  }

  @override
  Future<void> write(String extensionId, Map<String, Object?> values) async {
    _pending[extensionId] = {...values};
    _timers[extensionId]?.cancel();
    _timers[extensionId] = Timer(delay, () => unawaited(_save(extensionId)));
  }

  /// Writes everything still waiting. Call it before the app quits.
  Future<void> flush() async {
    for (final id in [..._pending.keys]) {
      await _save(id);
    }
    await Future.wait(_writing.values);
  }

  Future<void> _save(String id) async {
    _timers.remove(id)?.cancel();
    final values = _pending.remove(id);
    if (values == null) return;
    final before = _writing[id];
    final f = _writing[id] = () async {
      await before;
      final file = _file(id);
      if (values.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await dir.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(values), flush: true);
      await tmp.rename(file.path);
    }();
    await f;
    if (identical(_writing[id], f)) _writing.remove(id);
  }
}
