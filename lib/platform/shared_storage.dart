import 'dart:io';

import 'package:flutter/services.dart';

import '../core/library_folder.dart';

/// Android's shared storage (SharedStorage.kt). Null elsewhere: a PC needs no asking, and iOS
/// has no folders outside the app's.
SharedStorage? sharedStorage() => Platform.isAndroid ? const _Android() : null;

class _Android implements SharedStorage {
  const _Android();
  static const _channel = MethodChannel('hon/storage');

  @override
  Future<String> home() async => (await _channel.invokeMethod<String>('home'))!;

  @override
  Future<bool> allowed() async => (await _channel.invokeMethod<bool>('allowed'))!;

  @override
  Future<bool> allow() async => (await _channel.invokeMethod<bool>('allow'))!;

  @override
  Future<String?> pick() async {
    try {
      return await _channel.invokeMethod<String>('pick');
    } on PlatformException {
      throw const UnusableFolder();
    }
  }

  @override
  Future<void> dateFolders(Map<String, DateTime> dates) =>
      _channel.invokeMethod('dateFolders', {for (final MapEntry(:key, :value) in dates.entries) key: value.millisecondsSinceEpoch});
}
