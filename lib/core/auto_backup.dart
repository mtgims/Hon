import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'backup.dart';
import 'l10n.dart';
import 'library_folder.dart' show FolderGone, whyFile;
import 'settings.dart';
import 'store.dart';

/// Saves a backup to the user's folder ([Settings.backupDir]) as often as `backup.every` says while
/// Hon runs, and keeps the last [most] of this device's. One that can't be saved shows in the save
/// banner until one is.
class AutoBackup extends ChangeNotifier implements Saved {
  AutoBackup(this.backups, this.settings, {required this.library, this.home = '', this.clock = DateTime.now}) {
    settings.part('backup.every').addListener(_changed);
  }
  final Backups backups;
  final Settings settings;

  /// The library's folder: backups in it would be read as titles.
  final String Function() library;
  /// Where they go until the user picks a folder; empty where they have to.
  final String home;
  final DateTime Function() clock;

  String get folder => settings.backupDir.isEmpty ? home : settings.backupDir;

  static const most = 5;

  @override
  String? error;

  int get _hours => int.tryParse(settings.s('backup.every')) ?? 0;

  /// Whether backups can go in [folder].
  bool fits(String folder) => !p.equals(folder, library()) && !p.isWithin(library(), folder);

  void _changed() {
    if (_hours > 0 || error == null) return;
    error = null;
    notifyListeners();
  }

  Future<void> saveIfDue() async {
    if (_hours == 0 || _saving != null) return;
    final last = settings.backupLast, now = clock();
    if (error == null && last != null && !last.isAfter(now) && now.difference(last) < Duration(hours: _hours)) return;
    await save().then((_) {}, onError: (Object _) {});
  }

  Future<void>? _saving;

  /// Now, whatever's due.
  Future<void> save() => _saving ??= _save().whenComplete(() => _saving = null);

  Future<void> _save() async {
    // Nothing yet, or a library that couldn't be read: it would push out the ones that have it.
    if (backups.shelf.entries.isEmpty || backups.busy) return;
    try {
      if (folder.isEmpty) throw StateError(tr('no folder is chosen'));
      final dir = Directory(folder);
      if (folder == home) await dir.create(recursive: true);
      if (!await dir.exists()) throw FolderGone(dir.path);
      final now = clock(), mark = settings.backupMark;
      String two(int n) => '$n'.padLeft(2, '0');
      final name = 'Hon ${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}${two(now.minute)}${two(now.second)} $mark.$backupExtension';
      await writeWhole(File(p.join(dir.path, name)), await backups.make());
      final ours = RegExp('^Hon \\d{4}-\\d\\d-\\d\\d \\d{6} $mark\\.$backupExtension\$');
      final all = [await for (final f in dir.list()) if (f is File && ours.hasMatch(p.basename(f.path))) f]..sort((a, b) => b.path.compareTo(a.path));
      for (final f in all.skip(most)) {
        await f.delete();
      }
      settings.backupLast = now;
      error = null;
    } on Exception catch (e) {
      error = whyFile(e);
      rethrow;
    } on StateError catch (e) {
      error = e.message;
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  @override
  Future<void> retry() => save();

  /// Nothing the user made waits here: it's all in the files it's made from.
  @override
  bool get unsaved => false;
  @override
  Future<void> flush() async {}
  @override
  String? get unreadable => null;
  @override
  Recovery? get recovered => null;
  @override
  void dismissRecovery() {}

  @override
  @visibleForTesting
  void show({String? error, String? unreadable, Recovery? recovered}) {
    this.error = error;
    notifyListeners();
  }
}
