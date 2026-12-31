import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef Battery = ({int percent, bool charging});

/// How full the battery is, now and each time it changes (Battery.kt, AppDelegate.swift). Nothing
/// on computers.
Stream<Battery> batteryChanges() => switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => const EventChannel('hon/battery').receiveBroadcastStream().map((e) {
          final [percent as int, charging as bool] = e as List;
          return (percent: percent, charging: charging);
        }),
      _ => const Stream.empty(),
    };
