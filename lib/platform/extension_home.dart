import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter/services.dart';

import 'cronet.dart' show cronetTransport;

const _ready = 'hon.extensionHome';

/// Android: a heap of their own for the extensions' engines, so the garbage they make doesn't
/// stop the screen. In a release build only another Flutter engine has one; HonEngine.kt starts
/// it, with no window, at [extensionHome], once per process. Null elsewhere.
Future<ExtensionHome?> openExtensionHome() async => Platform.isAndroid ? await (_opened ??= _open()) : null;

Future<ExtensionHome>? _opened;

Future<ExtensionHome> _open() async {
  final ready = ReceivePort();
  IsolateNameServer.removePortNameMapping(_ready);
  IsolateNameServer.registerPortWithName(ready.sendPort, _ready);
  try {
    await Awake.within(const MethodChannel('hon/background').invokeMethod<void>('extensionHome'), const Duration(seconds: 10));
    return ExtensionHome(await Awake.within(ready.first, const Duration(seconds: 10)) as SendPort);
  } finally {
    ready.close();
    IsolateNameServer.removePortNameMapping(_ready);
  }
}

/// Where that engine starts. Its first isolate runs on Android's main thread, so the work goes to
/// one beside it.
@pragma('vm:entry-point')
void extensionHome() {
  final ready = IsolateNameServer.lookupPortByName(_ready);
  if (ready != null) Isolate.spawn(serveExtensions, (ready, cronetTransport));
}
