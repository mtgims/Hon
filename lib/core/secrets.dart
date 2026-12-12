import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'l10n.dart';

/// OS keyring; never in settings or exports.
///
/// A keyring that can't be read is never written: what's set then lasts until Hon closes, and
/// [problem] says why. Writing over it would replace sign-ins Hon couldn't see with empty ones.
class Secrets extends ChangeNotifier {
  final _v = <String, String>{};
  FlutterSecureStorage? _s;
  final Future<bool> Function() _available;
  Secrets([this._s = const FlutterSecureStorage(), this._available = keyringAvailable]);

  /// Why sign-ins won't outlast this run, in words for the user; null while the keyring keeps
  /// them (or none is used, as in tests).
  String? problem;

  bool get persistent => _s != null;

  void dismissProblem() {
    problem = null;
    notifyListeners();
  }

  /// The Linux plugin aborts the process when no Secret Service answers, so ask D-Bus first.
  /// HON_NO_KEYRING=1 keeps test runs away from the user's real credentials.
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
    if (_s == null) return;
    if (!await _available()) return _stop(tr('no keyring is running'));
    try {
      _v.addAll(await _s!.readAll());
    } catch (e) {
      _stop('$e');
    }
  }

  void _stop(String why) {
    _s = null;
    problem = why;
    notifyListeners();
  }

  Iterable<String> get known => _v.keys;
  String operator [](String k) => _v[k] ?? '';

  Future<void> set(String k, String v) async {
    v = v.trim();
    // No notice: what pages show of a secret (signed in, a key set) the extensions announce. Sites
    // refresh cookies all the time, and each save rebuilt every page that watches secrets.
    v.isEmpty ? _v.remove(k) : _v[k] = v;
    final s = _s;
    if (s == null) return;
    try {
      v.isEmpty ? await s.delete(key: k) : await s.write(key: k, value: v);
    } catch (e) {
      _stop('$e');
    }
  }
}
