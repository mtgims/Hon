import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/telemetry.dart';

void main() {
  const ms = 1000;

  test('a late tick while the app is in front is a stall', () {
    final c = StallClock(0);
    expect(c.tick(10 * ms), isNull);
    expect(c.tick(130 * ms), 110);
    expect(c.tick(170 * ms), isNull, reason: 'under 40 ms late');
  });

  test('time frozen in the background is not a stall, whichever comes first after it', () {
    final c = StallClock(0);
    c.life(front: false, now: 5 * ms);
    expect(c.tick(35000 * ms), isNull, reason: 'the first tick after the thaw, before the app hears it is back');

    final d = StallClock(0);
    d.life(front: false, now: 5 * ms);
    d.life(front: true, now: 35000 * ms);
    expect(d.tick(35001 * ms), isNull, reason: 'back in front just before the late tick');
    expect(d.tick(35200 * ms), 189, reason: 'from then on stalls count again');
  });

  test('a stall that began in front and ended after the app left is not counted', () {
    final c = StallClock(0);
    c.life(front: false, now: 50 * ms);
    expect(c.tick(300 * ms), isNull);
  });
}
