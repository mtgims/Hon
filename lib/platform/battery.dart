import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef Battery = ({int percent, bool charging});

/// Where Linux tells of batteries and chargers.
@visibleForTesting
var powerSupplies = Directory('/sys/class/power_supply');

/// How full the battery is, now and each time it changes. Nothing on a computer without one.
/// Phones and Macs tell (Battery.kt, AppDelegate.swift); Linux and Windows are asked each half
/// minute.
Stream<Battery> batteryChanges() => switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.macOS => const EventChannel('hon/battery').receiveBroadcastStream().map((e) {
          final [percent as int, charging as bool] = e as List;
          return (percent: percent, charging: charging);
        }),
      TargetPlatform.linux => askedAgain(() => linuxBattery(powerSupplies)),
      TargetPlatform.windows when Platform.isWindows => askedAgain(() async => _windowsBattery()),
      _ => const Stream.empty(),
    };

@visibleForTesting
Stream<Battery> askedAgain(Future<Battery?> Function() ask, {Duration every = const Duration(seconds: 30)}) {
  Timer? timer;
  Battery? last;
  late final StreamController<Battery> out;
  Future<void> look() async {
    final now = await ask();
    if (now == null || now == last || out.isClosed) return;
    out.add(last = now);
  }

  out = StreamController(
    onListen: () {
      unawaited(look());
      timer = Timer.periodic(every, (_) => unawaited(look()));
    },
    onCancel: () {
      timer?.cancel();
      unawaited(out.close());
    },
  );
  return out.stream;
}

/// The batteries in [dir] as one. A mouse's or a
/// controller's has the scope Device.
@visibleForTesting
Future<Battery?> linuxBattery(Directory dir) async {
  Future<String> read(Directory d, String name) async {
    try {
      return (await File('${d.path}/$name').readAsString()).trim();
    } on FileSystemException {
      return '';
    }
  }

  final found = <Battery>[];
  try {
    await for (final d in dir.list()) {
      final at = Directory(d.path);
      if (await read(at, 'type') != 'Battery' || await read(at, 'scope') == 'Device') continue;
      final percent = int.tryParse(await read(at, 'capacity'));
      if (percent == null) continue;
      final status = await read(at, 'status');
      found.add((percent: percent.clamp(0, 100), charging: status == 'Charging' || status == 'Full' || status == 'Not charging'));
    }
  } on FileSystemException {
    return null;
  }
  if (found.isEmpty) return null;
  // Some laptops have two, used one after the other.
  return (percent: found.fold(0, (n, b) => n + b.percent) ~/ found.length, charging: found.any((b) => b.charging));
}

/// SYSTEM_POWER_STATUS.
final class _PowerStatus extends Struct {
  @Uint8()
  external int acLine, batteryFlag, percent, saver;
  @Uint32()
  external int lifeTime, fullLifeTime;
}

Battery? _windowsBattery() => using((arena) {
      final get = DynamicLibrary.open('kernel32.dll')
          .lookupFunction<Int32 Function(Pointer<_PowerStatus>), int Function(Pointer<_PowerStatus>)>('GetSystemPowerStatus');
      final s = arena<_PowerStatus>();
      if (get(s) == 0) return null;
      const none = 128, unknown = 255;
      final flag = s.ref.batteryFlag, percent = s.ref.percent;
      if (flag == unknown || flag & none != 0 || percent == unknown) return null;
      return (percent: percent, charging: s.ref.acLine == 1);
    });
