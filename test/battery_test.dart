// The battery of computers, from folders laid out as the kernel's /sys/class/power_supply.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/platform/battery.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('hon_battery'));
  tearDown(() => dir.delete(recursive: true));

  void supply(String name, Map<String, String> files) {
    for (final MapEntry(:key, :value) in files.entries) {
      File('${dir.path}/$name/$key')
        ..createSync(recursive: true)
        ..writeAsStringSync('$value\n');
    }
  }

  test("a laptop's battery, and whether it is plugged in", () async {
    supply('AC', {'type': 'Mains', 'online': '0'});
    supply('BAT0', {'type': 'Battery', 'capacity': '82', 'status': 'Discharging'});
    expect(await linuxBattery(dir), (percent: 82, charging: false));
    supply('BAT0', {'status': 'Charging', 'capacity': '83'});
    expect(await linuxBattery(dir), (percent: 83, charging: true));
    // Held at a limit the user set, with the charger in.
    supply('BAT0', {'status': 'Not charging', 'capacity': '80'});
    expect(await linuxBattery(dir), (percent: 80, charging: true));
  });

  test('two batteries are one', () async {
    supply('BAT0', {'type': 'Battery', 'capacity': '100', 'status': 'Not charging'});
    supply('BAT1', {'type': 'Battery', 'capacity': '40', 'status': 'Charging'});
    expect(await linuxBattery(dir), (percent: 70, charging: true));
  });

  test("none on a computer without one: not a wireless mouse's, nor where the folder is missing", () async {
    supply('hidpp_battery_0', {'type': 'Battery', 'scope': 'Device', 'capacity': '55', 'status': 'Discharging'});
    expect(await linuxBattery(dir), isNull);
    expect(await linuxBattery(Directory('${dir.path}/gone')), isNull);
  });

  testWidgets('it is asked each half minute, told only when it changes, and no more once nobody listens', (t) async {
    var percent = 50, asked = 0;
    final told = <int>[];
    final off = askedAgain(() async {
      asked++;
      return (percent: percent, charging: false);
    }).listen((b) => told.add(b.percent));
    await t.pump(const Duration(seconds: 61));
    expect((told.toString(), asked), ('[50]', 3));
    percent = 49;
    await t.pump(const Duration(seconds: 30));
    expect(told, [50, 49]);
    unawaited(off.cancel());
    await t.pump(const Duration(minutes: 5));
    expect(asked, 4);
  });
}
