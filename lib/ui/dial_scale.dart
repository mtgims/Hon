import 'dart:math' as math;

/// Where a list's chapters are on a dial, each as far from the next as any other. Chapters are
/// counted from the first, whatever their numbers.
class DialScale {
  DialScale(List<double?> numbers) : _named = numbers, _numbers = List.filled(numbers.length, 0) {
    // One without a number, or out of order, counts as the one before it.
    var highest = 0.0;
    for (final (i, n) in numbers.indexed) {
      if (n != null && n.isFinite && n > highest) highest = n;
      _numbers[i] = highest;
    }
  }

  final List<double?> _named;
  final List<double> _numbers;

  static const _nearest = .9;

  int get last => _numbers.length - 1;
  double numberAt(int i) => _numbers[i];

  String name(int i) {
    final n = _named[i] ?? _numbers[i];
    return n == n.roundToDouble() ? '${n.toInt()}' : '$n';
  }

  /// Chapters in a degree when one swipe goes through all of them.
  late final double whole = math.max(_nearest, _numbers.length / 75);

  /// Chapters in a degree with the finger [over] the dial's top: one by one from 110 up.
  double zoomAt(double over) => whole * math.pow(_nearest / whole, ((over + 10) / 120).clamp(0, 1));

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

  /// What's marked with [at] on top and [zoom] chapters in a degree: round numbers, those [apart]
  /// degrees from each other with their name, and both ends.
  List<({int at, String? name})> marks(double at, double zoom, {required double apart}) {
    const reach = 52, least = 1.0;
    final each = (_numbers[last] - _numbers[0]) / math.max(1, last) * zoom;
    final small = _round(1.1 * each);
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
