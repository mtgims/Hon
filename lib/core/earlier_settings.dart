import 'dart:io';

import 'package:flutter/foundation.dart';

import 'settings.dart';
import 'store.dart';

/// Settings as they were before something replaced many at once (an import, a reset, deleting
/// every rule), to go back to. Each is on the disk before the change is made; without that there
/// is no change.
class EarlierSettings extends ChangeNotifier {
  EarlierSettings(this.settings, this.file);
  final Settings settings;
  final JsonFile file;

  static const most = 10;

  // Newest first.
  var _kept = <({DateTime at, Map<String, dynamic> values})>[];

  List<DateTime> get times => [for (final k in _kept) k.at];

  Future<void> load() async => _kept = await file.readAs(_parse) ?? [];

  static List<({DateTime at, Map<String, dynamic> values})> _parse(Object? j) => [
        for (final x in j as List) (at: DateTime.parse((x as Map)['at'] as String), values: (x['values'] as Map).cast<String, dynamic>()),
      ];

  Future<void> import(Map<String, dynamic> j) => _replacing(() => settings.import(j));
  Future<void> resetAll() => _replacing(settings.resetAll);
  Future<void> deleteRules() => _replacing(() => settings.rules = []);

  /// The settings now are kept in the place of those gone back to.
  Future<void> goBack(DateTime at) async {
    final to = _kept.where((k) => k.at == at).firstOrNull;
    if (to != null) await _replacing(() => settings.restore(to.values), without: at);
  }

  Future<void> _replacing(void Function() change, {DateTime? without}) async {
    final before = _kept;
    _kept = [(at: DateTime.now(), values: settings.snapshot()), for (final k in _kept) if (k.at != without) k].take(most).toList();
    file.schedule(() => [for (final k in _kept) {'at': k.at.toIso8601String(), 'values': k.values}]);
    try {
      await file.flush();
      if (file.unsaved) throw FileSystemException(file.unreadable ?? file.error ?? '');
    } on Exception {
      _kept = before;
      rethrow;
    }
    change();
    notifyListeners();
  }
}
