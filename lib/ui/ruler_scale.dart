import 'dart:math' as math;

/// Where a list's chapters are on a ruler, each as far from the next as any other. Chapters are
/// counted from the first, whatever their numbers.
class RulerScale {
  RulerScale(List<double?> numbers) : _named = numbers, _numbers = List.filled(numbers.length, 0) {
    // One without a number, or out of order, counts as the one before it.
    var highest = 0.0;
    for (final (i, n) in numbers.indexed) {
      if (n != null && n.isFinite && n > highest) highest = n;
      _numbers[i] = highest;
    }
  }

  final List<double?> _named;
  final List<double> _numbers;

  /// Chapters in a pixel, one by one.
  static const _nearest = .125;

  int get last => _numbers.length - 1;
  double numberAt(int i) => _numbers[i];

  String name(int i) {
    final n = _named[i] ?? _numbers[i];
    return n == n.roundToDouble() ? '${n.toInt()}' : '$n';
  }

  /// Chapters in a pixel when one swipe goes through all of them.
  late final double whole = math.max(_nearest, _numbers.length / 300);

  /// Chapters in a pixel with the finger [up] from where it started: one by one from 144 on.
  double zoomAt(double up) => whole * math.pow(_nearest / whole, ((up - 24) / 120).clamp(0, 1));

  /// The first chapter numbered [number] or more.
  int _from(double number) {
    var low = 0, high = last;
    while (low < high) {
      final mid = (low + high) >> 1;
      _numbers[mid] < number ? low = mid + 1 : high = mid;
    }
    return low;
  }

  int _round(double least) {
    for (var by = 1;; by *= 10) {
      for (final n in [by, by * 2, by * 5]) {
        if (n >= least) return n;
      }
    }
  }

  /// What's marked [reach] pixels either way of [at] with [zoom] chapters in one: round numbers,
  /// those [apart] pixels from each other with their name, and both ends.
  List<({int at, String? name})> marks(double at, double zoom, {required double reach, required double apart}) {
    const least = 5.0;
    final each = (_numbers[last] - _numbers[0]) / math.max(1, last) * zoom;
    final small = _round(least * 1.1 * each);
    var big = _round(apart * each);
    if (big % small != 0) big = small * (big / small).ceil();
    final found = <({int at, String? name})>[];
    double? before, named;
    final low = at - reach * zoom, high = at + reach * zoom;
    void end(int i) => i >= low && i <= high ? found.add((at: i, name: name(i))) : null;
    end(0);
    var n = (_numbers[math.max(0, low.ceil())] / small).ceil() * small;
    for (; n <= _numbers[last]; n += small) {
      final i = _from(n.toDouble());
      if (i > high) break;
      if (i <= 0 || i >= last || i < low) continue;
      if (before != null && (i - before) / zoom < least) continue;
      before = i.toDouble();
      final room = n % big == 0 && i / zoom > apart && (last - i) / zoom > apart && (named == null || (i - named) / zoom >= apart * .9);
      if (room) named = before;
      found.add((at: i, name: room ? '$n' : null));
    }
    end(last);
    return found;
  }
}
