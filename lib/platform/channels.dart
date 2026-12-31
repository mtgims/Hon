import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../core/background.dart';
import '../core/downloads.dart';
import '../core/l10n.dart';
import '../core/settings.dart';
import '../core/shelf.dart';

/// Android's side of background work: KeepRunning.kt keeps downloads going with the screen off,
/// ChapterCheck.kt runs [ScheduledChecks] and shows what they found, Network.kt says whether the
/// network is paid by use, and a notice's tap opens a
/// section with [open].
class AndroidBackground {
  static const _channel = MethodChannel('hon/background');
  static KeepRunning? _keep;

  static void start(Downloads downloads, Settings settings, Shelf shelf,
      {required Future<int?> Function() check, required Future<void> Function() flush, required void Function(String section) open}) {
    if (!Platform.isAndroid) return;
    _keep = KeepRunning(downloads, settings, (text) => unawaited(_channel.invokeMethod('show', {'text': text, 'channel': tr('Downloads')})));
    final checks = ScheduledChecks(shelf, settings,
        check: check,
        flush: flush,
        schedule: (hours) => unawaited(_channel.invokeMethod('schedule', hours)),
        allow: () async => await const MethodChannel('hon/window').invokeMethod<bool>('allowNotices') ?? false);
    _channel.setMethodCallHandler((c) async {
      switch (c.method) {
        case 'check':
          final n = await checks.run();
          return n == null ? null : {'title': n.title, 'lines': n.lines, 'channel': tr('New chapters')};
        case 'stopCheck':
          shelf.stopCheck();
        case 'open':
          open('${c.arguments}');
        case 'ended':
          _keep?.ended(inFront: WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
        case 'started':
          _keep?.started();
        case 'metered':
          downloads.metered = c.arguments as bool;
      }
      return null;
    });
    // Until Android says which network it is.
    downloads.metered = true;
    unawaited(_channel.invokeMethod('watchNetwork'));
  }

  /// Hon is in front again.
  static void inFront() => _keep?.again();

  /// The library is read: a scheduled check waiting for it can go on.
  static void ready() {
    if (Platform.isAndroid) unawaited(_channel.invokeMethod('ready'));
  }
}

/// What the user called this phone, or its model. Null where the system has no such name.
Future<String?> systemDeviceName() async => Platform.isAndroid ? await const MethodChannel('hon/window').invokeMethod<String>('deviceName') : null;

/// hon:// links from the platform: [open] gets the one Hon was started with, then each one
/// that comes while it runs.
Future<void> listenForLinks(void Function(String link) open) async {
  const links = MethodChannel('hon/links');
  links.setMethodCallHandler((c) async {
    if (c.method == 'open') open('${c.arguments}');
  });
  try {
    final first = await links.invokeMethod<String>('initial');
    if (first != null) open(first);
  } on MissingPluginException {
    // Linux and Windows pass links as arguments instead.
  }
}

/// Android starts a checkup when its activity is started with `--ez checkup true`.
void listenForCheckups(Future<void> Function() run) => const MethodChannel('hon/checkup').setMethodCallHandler((_) => run());
