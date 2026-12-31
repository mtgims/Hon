// The time and battery over a page.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/platform/battery.dart';
import 'package:hon/ui/reader_clock.dart';
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;
import 'touch_test.dart' show reader;

void main() {
  const battery = EventChannel('hon/battery');
  late DateTime now;
  MockStreamHandlerEventSink? sink;
  var left = false;

  Future<void> open(WidgetTester t, {bool number = false}) async {
    await start(t);
    now = DateTime(2026, 12, 31, 21, 5, 40);
    ReaderClock.now = () => now;
    addTearDown(() => ReaderClock.now = DateTime.now);
    left = false;
    t.binding.defaultBinaryMessenger.setMockStreamHandler(battery, MockStreamHandler.inline(onListen: (_, s) {
      sink = s;
      s.success([82, false]);
    }, onCancel: (_) => left = true));
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockStreamHandler(battery, null));
    app.settings
      ..set('reader.clock', true)
      ..set('reader.pageNumber', number);
    await t.pumpWidget(MediaQuery(data: MediaQueryData.fromView(t.view).copyWith(alwaysUse24HourFormat: true), child: reader()));
    await t.pump();
    await t.pump();
  }

  Future<void> pass(WidgetTester t, Duration d) {
    now = now.add(d);
    return t.pump(d);
  }

  testWidgets('it changes on the minute, the battery when the phone says, and nothing is asked once the reader closes', (t) async {
    await open(t);
    expect(find.text('21:05'), findsOneWidget);
    expect(find.text('82%'), findsOneWidget);
    expect(find.text('1 / 6'), findsNothing);
    await pass(t, const Duration(seconds: 19));
    expect(find.text('21:05'), findsOneWidget);
    await pass(t, const Duration(seconds: 1));
    expect(find.text('21:06'), findsOneWidget);
    await pass(t, const Duration(seconds: 60));
    expect(find.text('21:07'), findsOneWidget);
    sink!.success([81, true]);
    await t.pump();
    await t.pump();
    expect(find.text('81%'), findsOneWidget);
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
    expect(left, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('beside the page number, it hides with it under the bars', (t) async {
    await open(t, number: true);
    expect(t.getCenter(find.text('1 / 6')).dy, moreOrLessEquals(t.getCenter(find.text('21:05')).dy, epsilon: 2));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('21:05'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a laptop that tells of its battery shows it', (t) async {
    await open(t);
    expect(find.text('21:05'), findsOneWidget);
    expect(find.text('82%'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(left, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a computer without a battery shows the time only', (t) async {
    final real = powerSupplies;
    powerSupplies = Directory('/nonexistent');
    addTearDown(() => powerSupplies = real);
    await open(t);
    expect(find.text('21:05'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
