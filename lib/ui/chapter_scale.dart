import 'dart:math' as math;

/// Where a list's chapters are, each as far from the next as any other. Chapters are
/// counted from the first, whatever their numbers.
class ChapterScale {
  ChapterScale(List<double?> numbers) : _named = numbers, _numbers = List.filled(numbers.length, 0) {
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
  int from(double number) {
    var low = 0, high = last;
    while (low < high) {
      final mid = (low + high) >> 1;
      _numbers[mid] < number ? low = mid + 1 : high = mid;
    }
    return low;
  }
}
