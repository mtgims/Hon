import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/foundation.dart';

import '../core/settings.dart';
import '../core/sync.dart';
import '../core/sync_extensions.dart';
import 'extensions.dart';

/// [Extensions] as sync carries them.
class SyncedExtensionsOf implements SyncedExtensions {
  SyncedExtensionsOf(this.extensions, this.settings);
  final Extensions extensions;
  final Settings settings;

  static const _switch = 'sync.extensions';

  @override
  Set<String> get off => settings.b(_switch) ? const {} : const {SyncedExtensions.repos, SyncedExtensions.extensions};

  @override
  Object get stamp => (extensions.saves, settings.versionOf(_switch));

  @override
  bool get whole => extensions.file.whole;

  @override
  bool get atOnce => false;

  @override
  void put(Things all) => throw UnsupportedError('Extensions take time');

  @override
  Things get things => off.isNotEmpty
      ? const {}
      : {
          SyncedExtensions.repos: {for (final r in extensions.repos) Extensions.address(r.url): {'name': r.name, 'keys': r.keys}},
          // Development code is on the computer it's written on.
          SyncedExtensions.extensions: {for (final i in extensions.installed.values) if (i.dev == null) i.id: extensions.described(i)..remove('version')},
        };

  @override
  Future<bool> save() async {
    try {
      await extensions.file.flush();
    } on Exception {
      // In the file's own error, which is shown and tried again.
      return false;
    }
    return !extensions.file.unsaved && extensions.file.unreadable == null;
  }

  @override
  Future<Map<String, String>> readRepos() async {
    final failed = <String, String>{};
    await extensions.updates(failed: failed);
    return failed;
  }

  @override
  bool has(String id) => extensions.installed.containsKey(id);

  @override
  bool signedIn(String id) =>
      (extensions.sources[id]?.signedIn ?? false) || Extension.secretKeysOf(extensions.installed[id]?.manifest ?? const {}).any((k) => extensions.hasSecret(id, k));

  @override
  String nameOf(String id) => '${extensions.installed[id]?.manifest['name'] ?? id}';

  @override
  Future<String?> follow(Waiting w, Map<String, String> failed) async {
    final Waiting(:kind, :id, :value) = w;
    if (kind == SyncedExtensions.repos) {
      value is Map ? extensions.trust(TrustedRepo.fromJson({...value, 'url': id})) : extensions.removeRepo(id);
    } else if (value is! Map) {
      if (has(id)) await extensions.uninstall(id);
    } else if (has(id)) {
      // Its address stays as it is here: a sign-in goes to it.
      extensions.setUp({...value, 'id': id}, add: false);
    } else {
      return extensions.bring({...value, 'id': id}, failed: failed);
    }
    return null;
  }

  @override
  void addListener(VoidCallback f) => extensions.addListener(f);
  @override
  void removeListener(VoidCallback f) => extensions.removeListener(f);
}
