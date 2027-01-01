// Where chapters are on the dial over a long list.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/dial_scale.dart';

DialScale upTo(int n) => DialScale([for (var i = 1; i <= n; i++) i.toDouble()]);

void main() {
  List<String> names(DialScale s, double at, double zoom) => [for (final m in s.marks(at, zoom, apart: 12)) ?m.name];

  test('the whole of a long series fits, its thousands named', () {
    final s = upTo(3612);
    expect(names(s, 1800, s.whole), ['1', '1000', '2000', '3000', '3612']);
  });

  test('zoomed in, chapters are marked one by one', () {
    final s = upTo(3612), marks = s.marks(2462, s.zoomAt(200), apart: 12);
    expect(s.zoomAt(200), closeTo(.9, .001));
    expect([for (final m in marks) ?m.name], ['2420', '2440', '2460', '2480', '2500']);
    expect([for (final m in marks.take(3)) s.name(m.at)], ['2417', '2418', '2419']);
  });

  test('the further up the finger, the finer', () {
    final s = upTo(3612);
    expect(s.zoomAt(-200), s.whole);
    expect(s.zoomAt(50), lessThan(s.whole));
    expect(s.zoomAt(90), lessThan(s.zoomAt(50)));
  });

  test('a short series needs no zoom out', () => expect(upTo(40).whole, .9));

  test('a mark is on the first chapter with its number, or the next there is', () {
    // 1 to 10, then from 51 on, two copies of each.
    final s = DialScale([for (var i = 1; i <= 10; i++) i.toDouble(), for (var i = 51; i <= 200; i++) ...[i.toDouble(), i.toDouble()]]);
    final hundred = s.marks(108, .9, apart: 12).firstWhere((m) => m.name == '100');
    expect(s.name(hundred.at), '100');
    expect(s.name(hundred.at - 1), '99');
  });

  test('chapters without a number, in between or out of order keep their place', () {
    final s = DialScale([null, 1, 1.5, null, 3, 2, 4]);
    expect([for (var i = 0; i <= s.last; i++) s.name(i)], ['0', '1', '1.5', '1.5', '3', '2', '4']);
    expect(s.marks(3, 1, apart: 12).first.at, 0);
  });
}
