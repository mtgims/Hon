import 'package:flutter/foundation.dart';

/// Counts notifications, so work derived from a notifier can be reused until the next one.
mixin Generation on ChangeNotifier {
  int generation = 0;

  @override
  void notifyListeners() {
    generation++;
    super.notifyListeners();
  }
}
