import 'dart:math' as math;
import 'dart:ui' show Size;

import 'page_trim.dart';
import 'reading_mode.dart' show tallPage;

/// [coverAlone] keeps page 1 on its own. Each of [strips] goes with the page before it (see
/// [stripsOf]); two pages side by side take a page with its strips as one. Each of [wide], a
/// drawing across two pages, stands alone, and the pairs start again after it, one page later when
/// that page is in [shifted].
List<List<int>> buildSpreads(int n,
    {required bool two, required bool coverAlone, Set<int> strips = const {}, Set<int> wide = const {}, Set<int> shifted = const {}}) {
  final units = <List<int>>[];
  for (var i = 0; i < n; i++) {
    if (strips.contains(i) && units.isNotEmpty) {
      units.last.add(i);
    } else {
      units.add([i]);
    }
  }
  if (!two) return units;
  final out = <List<int>>[];
  var u = 0;
  if (coverAlone && units.isNotEmpty) {
    out.add(units[0]);
    u = 1;
  }
  bool alone(int u) => wide.contains(units[u].first);
  while (u < units.length) {
    final later = u > 0 && alone(u - 1) && shifted.contains(units[u].first);
    final pair = !alone(u) && !later && u + 1 < units.length && !alone(u + 1);
    out.add([...units[u], if (pair) ...units[u + 1]]);
    u += pair ? 2 : 1;
  }
  return out;
}

/// Pages that continue the one before: as wide, and under a third of its height. Some
/// uploads cut each page into a page and a thin strip (1500 + 100 px, or + 420 for a cover).
Set<int> stripsOf(Map<int, Size> sizes, int n) {
  final out = <int>{};
  Size? base;
  for (var i = 0; i < n; i++) {
    final s = sizes[i];
    if (s == null) {
      base = null;
    } else if (base != null && (s.width - base.width).abs() <= 2 && s.height * 3 < base.height) {
      out.add(i);
    } else {
      base = s;
    }
  }
  return out;
}

/// Drawings wider than the chapter's pages: wider than tall, and 1.3 times as wide as the pages
/// around them. Pages cut into short pieces are all as wide as each other.
Set<int> wideOf(Map<int, Size> sizes, int n) {
  double? around(int i) {
    final near = <double>[];
    for (final step in const [-1, 1]) {
      for (var k = i + step, found = 0; k >= 0 && k < n && found < 3; k += step) {
        if (sizes[k] case final s?) {
          near.add(s.width);
          found++;
        }
      }
    }
    near.sort();
    return near.isEmpty ? null : near[(near.length - 1) ~/ 2];
  }

  return {
    for (final MapEntry(key: i, value: s) in sizes.entries)
      if (s.width > s.height)
        if (around(i) case final w? when s.width >= w * 1.3) i,
  };
}

/// Continuous mode's measures: the view's width, the strip's width in percent of it, whether wide
/// drawings use all of it, the gap between pages and the zoom.
typedef StripLayout = ({double viewWidth, double maxWidth, bool wideFull, double gap, double zoom});

/// What the reader shows of a chapter, apart from drawing it: which page it's on, the pages'
/// sizes as they load, which thin strips join the page above, how pages pair into spreads, where
/// each page sits in continuous mode, and which pages to load or measure ahead.
class ReaderSession {
  /// The series, for what's kept per series.
  String seriesKey;
  final int count;
  int page;
  ReaderSession({required this.seriesKey, required this.count, int start = 0}) : page = start.clamp(0, count > 0 ? count - 1 : 0);

  // Kept per series while Hon runs, so the next chapter opens the same way.
  static final _tall = <String, bool>{};
  static final _stripZoom = <String, double>{};

  /// How the first page opened looked: tall (read like manhwa) or not; null until known.
  bool? get tall => _tall[seriesKey];

  set tall(bool? v) => v == null ? _tall.remove(seriesKey) : _tall[seriesKey] = v;

  /// Decides [tall] from a page's size in the file.
  void decideShape(Size size) => tall = size.width > 0 && size.height / size.width >= tallPage;

  /// Continuous mode zoomed out below the screen's width; null at the screen's width.
  double? get keptZoom => _stripZoom[seriesKey];

  /// Zooming out is kept, zooming in isn't.
  void zoomedTo(double z) {
    if (z < .99) {
      _stripZoom[seriesKey] = z;
    } else if (z <= 1.01) {
      _stripZoom.remove(seriesKey);
    }
  }

  /// False when [p] is the page already, or isn't one.
  bool turnTo(int p) {
    if (p == page || p < 0 || p >= count) return false;
    page = p;
    return true;
  }

  /// Aspect (height / width) of the pages measured so far.
  final heights = <int, double>{};

  /// Size in the file of the pages measured so far.
  final sizes = <int, Size>{};

  Set<int> strips = {};

  /// See [wideOf].
  Set<int> drawings = {};

  /// Takes the [sizes] filled in before the chapter shows.
  void sizesKnown() {
    sizes.forEach((i, s) => heights[i] = s.height / s.width);
    strips = stripsOf(sizes, count);
    drawings = wideOf(sizes, count);
  }

  /// Notes a page's size in the file. False when it was known already.
  bool measured(int i, Size size) {
    if (sizes[i] == size) return false;
    heights[i] = size.height / size.width;
    sizes[i] = size;
    strips = stripsOf(sizes, count);
    drawings = wideOf(sizes, count);
    return true;
  }

  /// The borders found around the pages, left out while [trim] is on.
  final cuts = <int, PageCut>{};
  bool trim = false;

  /// Two pages side by side start at the right.
  bool rtl = false;

  /// What is left out of page [i] as it shows now. Two pages side by side stay whole where they
  /// meet, for a drawing over both, and as high as each other.
  PageCut cutOf(int i) {
    final own = cuts[i];
    if (!trim || own == null) return noCut;
    final at = spreadOf(i), spread = at < spreads.length ? spreads[at] : [i];
    if (spread.length > 2 || spread.skip(1).any(_joined.contains)) return noCut;
    if (spread.length < 2) return own;
    final first = spread.first == i, other = cuts[first ? spread.last : spread.first] ?? own;
    final leftOne = first != rtl;
    return (left: leftOne ? own.left : 0, top: math.min(own.top, other.top), right: leftOne ? 0 : own.right, bottom: math.min(own.bottom, other.bottom));
  }

  /// Page [i]'s size in the file without what is left out of it.
  Size? shownSize(int i) {
    final s = sizes[i], c = cutOf(i);
    return s == null ? null : Size(s.width * (1 - c.left - c.right), s.height * (1 - c.top - c.bottom));
  }

  Set<int> joined(bool joinStrips) => joinStrips ? strips : const {};

  /// Drawings across two pages, of the pages measured so far.
  Set<int> get _wide => {for (final MapEntry(:key, :value) in sizes.entries) if (value.width > value.height && !strips.contains(key)) key};

  List<List<int>> spreads = [];
  Set<int> _joined = const {};

  /// Pairs the pages into spreads. True when they changed, so the page's spread may have moved.
  bool layOut({required bool two, required bool coverAlone, required bool joinStrips}) {
    _joined = joined(joinStrips);
    final next = buildSpreads(count, two: two, coverAlone: coverAlone, strips: _joined, wide: two ? _wide : const {}, shifted: _shifted);
    if (_same(next, spreads)) return false;
    spreads = next;
    return true;
  }

  /// Pages after a wide drawing from which the pairs start one page later.
  final _shifted = <int>{};

  /// Moves the pairs around the page by one, from the last wide drawing up to the next. False when
  /// there is none before it: those go from the chapter's start, as `coverAlone` says.
  bool shift({required bool joinStrips}) {
    final before = [for (final w in _wide) if (w <= page) w];
    if (before.isEmpty) return false;
    final join = joined(joinStrips);
    var first = before.reduce((a, b) => a > b ? a : b) + 1;
    while (join.contains(first)) {
      first++;
    }
    if (!_shifted.remove(first)) _shifted.add(first);
    return true;
  }

  static bool _same(List<List<int>> a, List<List<int>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].length != b[i].length) return false;
      for (var k = 0; k < a[i].length; k++) {
        if (a[i][k] != b[i][k]) return false;
      }
    }
    return true;
  }

  int spreadOf(int p) {
    final i = spreads.indexWhere((s) => s.contains(p));
    return i < 0 ? 0 : i;
  }

  /// Pages joined with the strips below them, as one picture each.
  List<List<int>> groupsOf(List<int> spread, {required bool joinStrips}) {
    final join = joined(joinStrips), groups = <List<int>>[];
    for (final i in spread) {
      if (groups.isNotEmpty && join.contains(i)) {
        groups.last.add(i);
      } else {
        groups.add([i]);
      }
    }
    return groups;
  }

  /// A page (with its strips) on a [view]-sized screen in a fit other than whole page; before it
  /// loads, the screen's size.
  Size fitSize(List<int> g, String fit, Size view) {
    final px = shownSize(g.first);
    final r = !g.every(heights.containsKey)
        ? null
        : g.length == 1 && px != null
            ? px.height / px.width
            : g.fold(0.0, (a, i) => a + heights[i]!);
    if (r == null) return view;
    return switch (fit) {
      'width' => Size(view.width, view.width * r),
      'height' => Size(view.height / r, view.height),
      _ => px == null ? view : Size(px.width, px.width * r),
    };
  }

  /// The page on screen is longer than the screen along the way pages turn, so a swipe moves along
  /// it instead of turning.
  bool overflows({required String fit, required String mode, required Size view, required bool joinStrips}) {
    if (fit == 'contain' || mode == 'webtoon' || spreads.isEmpty) return false;
    final i = spreadOf(page);
    final join = joined(joinStrips);
    if (i >= spreads.length || spreads[i].length != 1 && !spreads[i].skip(1).every(join.contains)) return false;
    final c = fitSize(spreads[i], fit, view);
    return mode == 'vertical' ? c.height > view.height + 1 : c.width > view.width + 1;
  }

  /// Continuous mode: page [i]'s width on the strip, before zooming.
  double widthOn(int i, StripLayout l) => l.wideFull && drawings.contains(i) ? l.viewWidth : l.viewWidth * (l.maxWidth / 100);

  /// Continuous mode: page [i]'s height on the strip with its gap. Before it loads, a page is
  /// taken as A4.
  double extent(int i, StripLayout l) => (widthOn(i, l) * (heights[i] ?? 1.414) + l.gap) * l.zoom;

  /// The [n] pages after this one, to load before they show.
  Iterable<int> ahead(int n) sync* {
    for (var i = page + 1; i <= page + n && i < count; i++) {
      yield i;
    }
  }

  final _measuring = <int>{};

  /// Pages around this one to measure before they show, so a strip is joined to its page before
  /// it could show alone: a page and its strip are two images, so a few spreads ahead. Each is
  /// counted as being measured until [measureDone].
  List<int> toMeasure(int preload) {
    final out = <int>[];
    final ahead = math.max(6, 2 * preload);
    for (var i = page - 1; i <= page + ahead; i++) {
      if (i < 0 || i >= count || sizes.containsKey(i) || !_measuring.add(i)) continue;
      out.add(i);
    }
    return out;
  }

  void measureDone(int i) => _measuring.remove(i);
}
