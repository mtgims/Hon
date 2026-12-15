import 'package:flutter/foundation.dart';

/// Counts notifications, so derived work can be reused until the next one.
mixin Generation on ChangeNotifier {
  int generation = 0;

  @override
  void notifyListeners() {
    generation++;
    super.notifyListeners();
  }
}

/// A version for each part of a store (a series, a category, a group of settings), so what's
/// worked out from one part is kept while the others change.
mixin PartVersions {
  int _every = 0;
  final _parts = <Object, int>{};

  /// Changes when [part] does, and when everything does.
  Object versionOf(Object part) => (_every, _parts[part] ?? 0);

  /// The versions as they are now, to compare with [versionOf] later.
  Object Function(Object part) versionsNow() {
    final every = _every, parts = Map.of(_parts);
    return (part) => (every, parts[part] ?? 0);
  }

  @protected
  void partChanged(Object part) => _parts.update(part, (v) => v + 1, ifAbsent: () => 1);

  @protected
  void allChanged() {
    _every++;
    _parts.clear();
  }
}
