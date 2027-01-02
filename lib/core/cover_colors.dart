import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'telemetry.dart';

/// The colour a cover is drawn around: the most prominent shade of its most prominent colour, or
/// null when it has none worth taking (a grey or black-and-white cover), so the page keeps the
/// theme's accent. All shades of a colour count together, each by how much of the cover it is and
/// how colourful: by the area alone, skin and brown hair would win most covers. [rgba] is a small
/// picture's pixels, four bytes each.
int? coverSeed(Uint8List rgba) {
  // 4 bits a channel, so each shade's colour is worked out once.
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
  // Around the colour wheel in steps of 5°.
  final hues = Float64List(72);
  final shades = <({int k, int hue, double weight})>[];
  var colorful = 0.0;
  for (var k = 0; k < 4096; k++) {
    final n = count[k];
    if (n == 0) continue;
    final (:light, :chroma, :hue) = _oklch(r[k] / n, g[k] / n, b[k] / n);
    // Greys, and shades too dark to tell from black.
    if (chroma < .04 || light < .15) continue;
    final at = (hue ~/ 5) % 72, weight = n * chroma;
    hues[at] += weight;
    colorful += weight;
    shades.add((k: k, hue: at, weight: weight));
  }
  // A speck of colour on a grey cover is no colour for the page.
  if (colorful / seen < .0012) return null;
  // A colour is what lies within 20° of it, the nearer the more.
  double around(int at) => [for (var d = -4; d <= 4; d++) hues[(at + d) % 72] * (5 - d.abs())].fold(0.0, (a, b) => a + b);
  var best = 0;
  var most = 0.0;
  for (var at = 0; at < 72; at++) {
    if (around(at) case final a when a > most) (best, most) = (at, a);
  }
  final k = shades.where((s) => ((s.hue - best + 36) % 72 - 36).abs() <= 4).reduce((a, b) => b.weight > a.weight ? b : a).k;
  final n = count[k];
  return 0xFF000000 | (r[k] ~/ n) << 16 | (g[k] ~/ n) << 8 | b[k] ~/ n;
}

/// A colour (0–255 a channel) in OKLCH, where equal steps look equal: HSL calls near-blacks and
/// creams vivid.
({double light, double chroma, double hue}) _oklch(double red, double green, double blue) {
  double linear(double v) => v <= 10.31475 ? v / 255 / 12.92 : math.pow((v / 255 + .055) / 1.055, 2.4).toDouble();
  double root(double v) => math.pow(v, 1 / 3).toDouble();
  final r = linear(red), g = linear(green), b = linear(blue);
  final l = root(.4122214708 * r + .5363325363 * g + .0514459929 * b);
  final m = root(.2119034982 * r + .6806995451 * g + .1073969566 * b);
  final s = root(.0883024619 * r + .2817188376 * g + .6299787005 * b);
  final x = 1.9779984951 * l - 2.4285922050 * m + .4505937099 * s, y = .0259040371 * l + .7827717662 * m - .8086757660 * s;
  return (
    light: .2104542553 * l + .7936177850 * m - .0040720468 * s,
    chroma: math.sqrt(x * x + y * y),
    hue: (math.atan2(y, x) * 180 / math.pi + 360) % 360,
  );
}

/// Every nth pixel of every nth row of a [width]×[height] picture, about 128 along its longer side.
Uint8List spread(ByteData rgba, int width, int height) {
  final step = math.max(1, math.max(width, height) ~/ 128);
  final from = rgba.buffer.asUint32List(rgba.offsetInBytes, width * height);
  final to = Uint32List(((width + step - 1) ~/ step) * ((height + step - 1) ~/ step));
  var n = 0;
  for (var y = 0; y < height; y += step) {
    for (var x = 0; x < width; x += step) {
      to[n++] = from[y * width + x];
    }
  }
  return to.buffer.asUint8List();
}

/// A decoded cover, four bytes a pixel.
typedef CoverPixels = ({ByteData rgba, int width, int height});

Future<int?> _seedOf(CoverPixels c) => Isolate.run(() => coverSeed(spread(c.rgba, c.width, c.height)));

typedef _Job = ({String key, Future<CoverPixels?> Function() pixels, bool Function()? moving});

/// Each cover's colour, worked out once and kept by the cover's name, so a title's page has its
/// colours from the first frame. Lists ask for it [soon], while they show the cover: a page that
/// asks only once it's open is drawn in the theme's accent first.
class CoverColors {
  CoverColors({this.file, this.keep = 4000, this.rest = const Duration(milliseconds: 150)}) {
    if (file != null) loaded = _load();
  }
  final int keep;

  /// Where they're kept between runs, in the cache: all of it can be worked out again.
  final File? file;
  Future<void> loaded = Future.value();
  Timer? _saving;
  Future<void> _written = Future.value();

  /// What a cover is kept under: the file doesn't say which covers were seen.
  static String _id(String key) => '${key.startsWith(_local) ? _local : ''}${sha1.convert(utf8.encode(key))}';
  static const _local = 'local:';

  /// Covers from the library's files, known from another run: the file may have changed since.
  final _old = <String>{};

  /// How long after the first of them [soon]'s are worked out, and how long a list that scrolls is
  /// left alone: reading a picture back takes the thread that draws.
  final Duration rest;
  final _seeds = <String, int?>{};
  final _asked = <String, Future<int?>>{};
  final _soon = <_Job>[];
  Timer? _resting;
  var _working = false;

  Future<void> _load() async {
    try {
      final all = jsonDecode(await file!.readAsString());
      if (all is! Map) return;
      for (final MapEntry(:key, :value) in all.entries) {
        if (key is! String || value is! int? || _seeds.containsKey(key)) continue;
        _seeds[key] = value;
        if (key.startsWith(_local)) _old.add(key);
      }
    } on FileSystemException {
      // None kept yet, or the cache was emptied.
    } on FormatException {
      // Worked out again.
    }
  }

  void _save() {
    if (file == null) return;
    _saving ??= Timer(const Duration(seconds: 2), () => unawaited(flush()));
  }

  /// Writes what isn't on disk yet.
  Future<void> flush() {
    if (_saving == null) return _written;
    _saving!.cancel();
    _saving = null;
    return _written = _written.then((_) async {
      final part = File('${file!.path}.part');
      try {
        await loaded;
        await file!.parent.create(recursive: true);
        await part.writeAsString(jsonEncode(_seeds));
        await part.rename(file!.path);
      } on FileSystemException {
        // A cache: what isn't kept is worked out again.
      }
    });
  }

  /// The cover still drawn in the place of each one that is loading.
  final _inPlace = <String, String>{};

  /// A list draws [shown] where [key] belongs until that one is in: a page opened meanwhile takes
  /// the colour of the cover that was tapped.
  void inPlaceOf(String key, String shown) {
    if (key == shown || _seeds.containsKey(_id(key))) return;
    _inPlace[key] = shown;
    if (_inPlace.length > keep) _inPlace.remove(_inPlace.keys.first);
  }

  /// Whether [key]'s colour is known, or that of the cover drawn in its place, and which (null:
  /// none, the theme's).
  (bool, int?) known(String key) {
    for (final k in [key, ?_inPlace[key]]) {
      final id = _id(k);
      if (_seeds.containsKey(id)) return (true, _seeds[id]);
    }
    return (false, null);
  }

  /// Known, and not to be looked at again.
  bool _sure(String id) => _seeds.containsKey(id) && !_old.contains(id);

  /// [key]'s colour, from the pixels [pixels] gives (null when the picture couldn't be had).
  Future<int?> of(String key, Future<CoverPixels?> Function() pixels) {
    final id = _id(key);
    if (_sure(id)) return Future.value(_seeds[id]);
    return _asked[key] ??= () async {
      try {
        final px = await Telemetry.span('cover.pixels', pixels);
        // A picture that couldn't be had is asked for again next time.
        if (px == null) return null;
        final seed = await Telemetry.span('cover.seed', () => _seedOf(px));
        _old.remove(id);
        _seeds[id] = seed;
        _inPlace.remove(key);
        _save();
        if (_seeds.length > keep) _seeds.remove(_seeds.keys.first);
        return seed;
      } finally {
        _asked.remove(key);
      }
    }();
  }

  /// Whether a list shows [key]'s cover, or its colour is being worked out.
  bool onItsWay(String key) => [key, ?_inPlace[key]].any((k) => _asked.containsKey(k) || _soon.any((j) => j.key == k));

  /// [of] at once, for a page just opened from a list that asked for it [soon]: the list has the
  /// picture already. Null when none did.
  Future<int?>? now(String key) {
    for (final k in [key, ?_inPlace[key]]) {
      if (_asked[k] case final going?) return going;
      final at = _soon.indexWhere((j) => j.key == k);
      if (at >= 0) return of(k, _soon.removeAt(at).pixels);
    }
    return null;
  }

  /// [of] ahead of its page, one cover at a time, and none while the list it's in is [moving].
  /// Gives how to take it back, once the cover is off the screen.
  void Function() soon(String key, Future<CoverPixels?> Function() pixels, {bool Function()? moving}) {
    if (_sure(_id(key))) return () {};
    final job = (key: key, pixels: pixels, moving: moving);
    _soon.add(job);
    _wait();
    return () {
      _soon.remove(job);
      if (_soon.isNotEmpty) return;
      _resting?.cancel();
      _resting = null;
    };
  }

  void _wait() {
    _resting ??= Timer(rest, () {
      _resting = null;
      _moving ? _wait() : unawaited(_work());
    });
  }

  bool get _moving => _soon.any((j) => j.moving?.call() ?? false);

  Future<void> _work() async {
    if (_working) return;
    _working = true;
    try {
      while (_soon.isNotEmpty && !_moving) {
        final job = _soon.removeAt(0);
        await of(job.key, job.pixels);
      }
    } finally {
      _working = false;
    }
    if (_soon.isNotEmpty) _wait();
  }
}
