import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Credentials live in the OS keyring, never in settings or exports.
class Secrets extends ChangeNotifier {
  final _v = <String, String>{};
  FlutterSecureStorage? _s;
  bool persistent = true;
  Secrets([this._s = const FlutterSecureStorage()]);

  /// The Linux plugin aborts the whole process when no Secret Service
  /// answers, so ask D-Bus first. HON_NO_KEYRING=1 keeps a profile
  /// (tests, screenshots) away from the user's real credentials.
  static Future<bool> keyringAvailable() async {
    if ((Platform.environment['HON_NO_KEYRING'] ?? '').isNotEmpty) return false;
    if (!Platform.isLinux) return true;
    try {
      final r = await Process.run('gdbus', [
        'call', '--session', '--timeout', '5', '--dest', 'org.freedesktop.DBus',
        '--object-path', '/org/freedesktop/DBus',
        '--method', 'org.freedesktop.DBus.StartServiceByName', 'org.freedesktop.secrets', '0',
      ]);
      return r.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  Future<void> load() async {
    if (_s == null || !await keyringAvailable()) {
      _s = null;
      persistent = false;
      return;
    }
    try {
      _v.addAll(await _s?.readAll() ?? {});
    } catch (_) {
      persistent = false; // no keyring available: session only
    }
  }

  Iterable<String> get known => _v.keys;
  String operator [](String k) => _v[k] ?? '';

  Future<void> set(String k, String v) async {
    v = v.trim();
    v.isEmpty ? _v.remove(k) : _v[k] = v;
    notifyListeners();
    if (_s == null) return;
    try {
      v.isEmpty ? await _s?.delete(key: k) : await _s?.write(key: k, value: v);
    } catch (_) {
      persistent = false;
      notifyListeners();
    }
  }
}
