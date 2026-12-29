import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('hon/motion');

/// Whether the system asks for less motion, now and at each change, where Flutter doesn't say:
/// Windows (Animation effects) and macOS (Reduce motion).
Future<void> listenForMotion(void Function(bool reduced) changed, {bool? here}) async {
  if (!(here ?? (Platform.isWindows || Platform.isMacOS))) return;
  _channel.setMethodCallHandler((c) async {
    if (c.method == 'changed') changed(c.arguments == true);
  });
  changed(await _channel.invokeMethod<bool>('reduced') ?? false);
}
