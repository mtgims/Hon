/// update.json and its signature. No Flutter imports: tool/update_manifest.dart
/// checks releases with this same code.
library;

import 'dart:convert';
import 'dart:ffi' show Abi;

import 'changelog.dart';
import 'package:extension_engine/ed25519.dart';

const defaultUpdateUrl = 'https://github.com/mtgims/hon/releases/latest/download/';
const releasesPage = 'https://github.com/mtgims/hon/releases';

/// Public halves of the keys that may sign updates (raw 32-byte Ed25519,
/// base64). To change keys, ship a release signed with the old key that
/// lists the new one here, and keep both until everyone has it.
const trustedUpdateKeys = ['79d/jHvAZHm9Xtbyq69AhcbWpMrlGDIYX+OEtnzthMI='];

/// Installed copies look for exactly these names under
/// releases/latest/download/. Never rename them.
abstract final class ReleaseFiles {
  static const linuxTar = 'hon-linux-x64.tar.gz';
  static const appImage = 'hon-linux-x64.AppImage';
  static const windowsZip = 'hon-windows-x64.zip';
  static const windowsSetup = 'hon-windows-x64-setup.exe';
  static const ios = 'hon-ios.ipa';

  static String? android([Abi? abi]) => switch (abi ?? Abi.current()) {
        Abi.androidArm64 => 'hon-android-arm64-v8a.apk',
        Abi.androidArm => 'hon-android-armeabi-v7a.apk',
        Abi.androidX64 => 'hon-android-x86_64.apk',
        _ => null,
      };
}

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}

class UpdateFile {
  final String name, sha256;
  final int size;
  const UpdateFile(this.name, this.sha256, this.size);
}

class UpdateManifest {
  final String version;
  final DateTime? date;
  final List<ChangeGroup> changes;
  final Map<String, UpdateFile> files;
  UpdateManifest(this.version, this.date, this.changes, this.files);

  Release get release => Release(version, date, changes);

  /// Checks [sig] (base64) against [keys] before reading anything in [json].
  static UpdateManifest verify(List<int> json, String sig, List<String> keys) {
    final List<int> s;
    try {
      s = base64.decode(sig.trim());
    } on FormatException {
      throw UpdateException('The update signature is unreadable');
    }
    if (!keys.any((k) => ed25519Verify(base64.decode(k), json, s))) {
      throw UpdateException('The update is not signed by the Hon developers, so it was not used');
    }
    return parse(utf8.decode(json));
  }

  static UpdateManifest parse(String text) {
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      if (j['app'] != 'hon') throw const FormatException('not a Hon update');
      final v = j['version'] as String;
      if (!isVersion(v)) throw FormatException('bad version $v');
      final files = <String, UpdateFile>{};
      for (final f in j['files'] as List) {
        final m = f as Map<String, dynamic>, name = m['name'] as String, hash = (m['sha256'] as String).toLowerCase();
        if (name.contains('/') || name.contains('\\') || !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
          throw FormatException('bad file entry $name');
        }
        files[name] = UpdateFile(name, hash, (m['size'] as num).toInt());
      }
      return UpdateManifest(v, DateTime.tryParse('${j['date']}'), [
        for (final g in j['changes'] as List? ?? const [])
          ChangeGroup('${(g as Map)['kind']}', [for (final i in g['items'] as List) '$i'])
      ], files);
    } on Exception catch (e) {
      throw UpdateException('The update description is unreadable ($e)');
    }
  }
}
