import 'package:flutter/gestures.dart';

/// Flutter gives a wheel's turn to the first widget that claims it, always the innermost list.
/// This lets what's around that list take the turn in its place.
class WheelClaims extends PointerSignalResolver {
  var _claims = 0;
  PointerSignalResolvedCallback? _instead;

  @override
  void register(PointerSignalEvent event, PointerSignalResolvedCallback callback) {
    _claims++;
    super.register(event, (e) => (_instead ?? callback)(e));
  }

  /// Takes the turn from the only widget that claimed it; not when another was there first.
  void takeOver(PointerSignalResolvedCallback callback) {
    if (_claims == 1) _instead ??= callback;
  }

  @override
  void resolve(PointerSignalEvent event) {
    try {
      super.resolve(event);
    } finally {
      _claims = 0;
      _instead = null;
    }
  }
}
