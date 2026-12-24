import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

/// The colour a cover is drawn around: its most vivid colour that covers a fair share of it,
/// or null when it has none worth taking (a grey or black-and-white cover), so the page keeps
/// the theme's accent. [rgba] is a small picture's pixels, four bytes each.
int? coverSeed(Uint8List rgba) {
  // 4 bits a channel: close shades fall in one bucket, which keeps a cover's noise from
  // splitting its main colour into many small ones.
  final count = Int32List(4096), r = Int32List(4096), g = Int32List(4096), b = Int32List(4096);
  var seen = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 128) continue;
    final k = (rgba[i] >> 4) << 8 | (rgba[i + 1] >> 4) << 4 | rgba[i + 2] >> 4;
    count[k]++;
    r[k] += rgba[i];
    g[k] += rgba[i + 1];
    b[k] += rgba[i + 2];
    seen++;
  }
  if (seen == 0) return null;
  int? best;
  var bestScore = 0.0;
  for (var k = 0; k < 4096; k++) {
    final n = count[k];
    if (n == 0) continue;
    final cr = r[k] / n / 255, cg = g[k] / n / 255, cb = b[k] / n / 255;
    final hi = math.max(cr, math.max(cg, cb)), lo = math.min(cr, math.min(cg, cb));
    final l = (hi + lo) / 2;
    final s = hi == lo ? 0.0 : (hi - lo) / (1 - (2 * l - 1).abs());
    // Vivid and neither near black nor near white, weighed by how much of the cover it is.
    if (s < .2 || l < .12 || l > .9) continue;
    final score = math.sqrt(n / seen) * s * (1 - (l - .5).abs() * 1.2);
    if (score > bestScore) {
      bestScore = score;
      best = 0xFF000000 | (r[k] ~/ n) << 16 | (g[k] ~/ n) << 8 | b[k] ~/ n;
    }
  }
  // A speck of colour on a grey cover is no colour for the page.
  return bestScore < .03 ? null : best;
}

/// Each cover's colour, worked out once and kept by the cover's name, so a title's page has its
/// colours from the first frame. Lists ask for it [soon], while they show the cover: a page that
/// asks only once it's open is drawn in the theme's accent first.
class CoverColors {
  CoverColors({this.keep = 4000, this.rest = const Duration(milliseconds: 120)});
  final int keep;

  /// How long no other cover came on screen before [soon]'s are worked out: never while scrolling.
  final Duration rest;
  final _seeds = <String, int?>{};
  final _asked = <String, Future<int?>>{};
  final _soon = <(String, Future<Uint8List?> Function())>[];
  Timer? _resting;
  var _working = false;

  /// Whether [key]'s colour is known, and which (null: none, the theme's).
  (bool, int?) known(String key) => _seeds.containsKey(key) ? (true, _seeds[key]) : (false, null);

  /// [key]'s colour, from the pixels [pixels] gives (null when the picture couldn't be had).
  Future<int?> of(String key, Future<Uint8List?> Function() pixels) {
    if (_seeds.containsKey(key)) return Future.value(_seeds[key]);
    return _asked[key] ??= () async {
      try {
        final px = await pixels();
        // A picture that couldn't be had is asked for again next time.
        if (px == null) return null;
        final seed = coverSeed(px);
        _seeds[key] = seed;
        if (_seeds.length > keep) _seeds.remove(_seeds.keys.first);
        return seed;
      } finally {
        _asked.remove(key);
      }
    }();
  }

  /// [of] ahead of its page, one cover at a time. Gives how to take it back, once the cover is
  /// off the screen.
  void Function() soon(String key, Future<Uint8List?> Function() pixels) {
    if (_seeds.containsKey(key)) return () {};
    final job = (key, pixels);
    _soon.add(job);
    _wait();
    return () {
      _soon.remove(job);
      if (_soon.isEmpty) _resting?.cancel();
    };
  }

  void _wait() {
    _resting?.cancel();
    _resting = Timer(rest, _work);
  }

  Future<void> _work() async {
    if (_working) return;
    _working = true;
    try {
      while (_soon.isNotEmpty && !(_resting?.isActive ?? false)) {
        final (key, pixels) = _soon.removeAt(0);
        await of(key, pixels);
      }
    } finally {
      _working = false;
    }
    if (_soon.isNotEmpty) _wait();
  }
}
