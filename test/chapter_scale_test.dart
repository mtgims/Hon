// How a long list of chapters is counted.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/chapter_scale.dart';

void main() {
  test('a number is the first chapter with it, or the next there is', () {
    // 1 to 10, then from 51 on, two copies of each.
    final s = ChapterScale([for (var i = 1; i <= 10; i++) i.toDouble(), for (var i = 51; i <= 200; i++) ...[i.toDouble(), i.toDouble()]]);
    expect(s.from(5), 4);
    expect(s.from(30), 10);
    expect(s.from(100), 108);
    expect(s.name(108), '100');
    expect(s.name(107), '99');
    expect(s.from(999), s.last);
  });

  test('chapters without a number, in between or out of order keep their place', () {
    final s = ChapterScale([null, 1, 1.5, null, 3, 2, 4]);
    expect([for (var i = 0; i <= s.last; i++) s.name(i)], ['0', '1', '1.5', '1.5', '3', '2', '4']);
  });
}
