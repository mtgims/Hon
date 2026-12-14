import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/reading_mode.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import '../sources/source.dart';
import 'chapters.dart';
import 'desktop.dart';
import 'gallery_card.dart' show displayTitle;
import 'settings_screen.dart' show OptTile, readerActions;
import 'tokens.dart';
import 'widgets.dart';

Map<String, String> get modeNames => {'ltr': tr('Left to right'), 'rtl': tr('Right to left'), 'vertical': tr('Vertical pages'), 'webtoon': tr('Continuous')};

/// For the reader's toolbar, where a label gets two short lines.
Map<String, String> get modeShortNames => {...modeNames, 'ltr': tr('Left to right', const {}, 'short'), 'rtl': tr('Right to left', const {}, 'short')};

Opt opt(String key) => options.firstWhere((o) => o.key == key);

/// [coverAlone] keeps page 1 on its own. Each of [strips] goes with the page before it (see
/// [stripsOf]); two pages side by side take a page with its strips as one.
List<List<int>> buildSpreads(int n, {required bool two, required bool coverAlone, Set<int> strips = const {}}) {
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
  for (; u < units.length; u += 2) {
    out.add([...units[u], if (u + 1 < units.length) ...units[u + 1]]);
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

/// Series by how the first page opened looked: tall (read like manhwa) or not. Kept while Hon
/// runs, so the next chapter opens at once.
final _tallSeries = <String, bool>{};

/// Continuous mode zoomed out below the screen's width, by series while Hon runs, so the next
/// chapter opens as narrow.
final _stripZoom = <String, double>{};

/// A reader that couldn't open, in words for the reader's loading screen.
class ReaderProblem implements Exception {
  final String message;
  const ReaderProblem(this.message);
  @override
  String toString() => message;
}

/// True from a tap that opens a reader until its screen is up, so a second tap meanwhile does
/// nothing.
final readerOpening = ValueNotifier(false);

/// The reader's screen while what it shows is fetched (a series, a chapter, an archive's pages):
/// up at once with a spinner, then the reader; what went wrong shows here, with Retry.
class ReaderLoading extends StatefulWidget {
  final String title;
  final Future<Widget> Function() load;
  const ReaderLoading({super.key, required this.title, required this.load});
  @override
  State<ReaderLoading> createState() => _ReaderLoadingState();
}

class _ReaderLoadingState extends State<ReaderLoading> {
  Widget? reader;
  Object? error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => readerOpening.value = false);
    _start();
  }

  Future<void> _start() async {
    try {
      final r = await widget.load();
      if (mounted) setState(() => reader = r);
    } catch (e) {
      if (mounted) setState(() => error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = reader;
    if (r != null) return r;
    final bg = Color(app.settings.i('reader.background'));
    final fg = bg.computeLuminance() > .5 ? Colors.black87 : Colors.white70;
    final e = error;
    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Stack(children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (e == null) ...[
                  Spinner(color: fg),
                  const SizedBox(height: 16),
                  Text(widget.title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg)),
                ] else ...[
                  Text('$e', textAlign: TextAlign.center, style: TextStyle(color: fg)),
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: () {
                      setState(() => error = null);
                      _start();
                    },
                    child: Text(tr('Retry')),
                  ),
                ],
              ]),
            ),
          ),
          Positioned(top: 4, left: 4, child: BackButton(color: fg)),
        ]),
      ),
    );
  }
}

class ReaderScreen extends StatefulWidget {
  final Gallery gallery;
  final List<LocalPage>? pages; // null reads from the source
  final int start;
  /// Offered on the last page.
  final Future<ChapterLink?>? next;
  const ReaderScreen(this.gallery, {super.key, this.pages, this.start = 0, this.next});
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> with SingleTickerProviderStateMixin {
  ChapterLink? _next;
  late final int count = widget.pages?.length ?? widget.gallery.pages;
  late int page = widget.start.clamp(0, count > 0 ? count - 1 : 0);
  bool menu = false, zoomed = false, edge = false, ctrl = false, madeFullscreen = false;
  DateTime lastWheel = DateTime(0);

  final _fingers = <int, Offset>{}; // touches on the page
  double wz = 1, wx = 0; // continuous mode
  double? seek; // page under the slider thumb
  String? _lastMode;
  double _lastW = 0;
  bool? _sysBars;
  String _orientation = '';
  bool? _awake;
  Offset _tapPos = Offset.zero;
  Timer? _tapWait;

  bool get bars => menu || edge;
  Timer? auto;
  List<List<int>> spreads = [];
  PageController? pager;
  final scroll = ScrollController();
  final heights = <int, double>{}; // aspect (h/w), webtoon mode
  final sizes = <int, Size>{}; // in pixels, as loaded
  Set<int> strips = {};
  final _measuring = <int>{};
  double viewW = 0, viewH = 0;
  final retryTick = <int, int>{};

  // Read in scroll and gesture handlers: worked out again only when a setting changes.
  String? _mode;
  String get mode => _mode ??= app.settings.modeFor(widget.gallery, tall: _tallSeries[widget.gallery.seriesKey]);

  /// Not known as manhwa and nothing picked: the opening page's shape decides. It is measured as
  /// it loads, so the mode changes before that page shows.
  bool get _shapeWanted =>
      !_tallSeries.containsKey(widget.gallery.seriesKey) &&
      app.settings.ownMode(widget.gallery) == null &&
      !app.settings.readsAsStrip(widget.gallery);

  void _measureShape() {
    final key = widget.gallery.seriesKey;
    final i = page, stream = _decoded(i).resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener l;
    void decided(bool tall) {
      stream.removeListener(l);
      _tallSeries[key] = tall;
      if (mounted) setState(() => _mode = null);
    }

    l = ImageStreamListener((info, _) {
      final size = _fileSize(i, info);
      info.dispose();
      decided(size.width > 0 && size.height / size.width >= tallPage);
    }, onError: (_, _) => decided(false));
    stream.addListener(l);
  }
  void _forgetMode() => _mode = null;

  @override
  void didUpdateWidget(ReaderScreen old) {
    super.didUpdateWidget(old);
    if (old.gallery.key == widget.gallery.key) return;
    _mode = null;
    if (_shapeWanted) WidgetsBinding.instance.addPostFrameCallback((_) => mounted && _shapeWanted ? _measureShape() : null);
  }
  bool get webtoon => mode == 'webtoon';

  ImageProvider image(int i) {
    if (widget.pages != null) return pageImage(widget.pages![i]);
    final g = widget.gallery;
    return AppImage('${g.key}#$i', (attempt) => _source.pageUrl(g, i, attempt: attempt),
        fix: (u, b) => _source.fixPage(u, b),
        // Preloaded pages of a chapter left behind aren't fetched.
        wanted: () => mounted && widget.gallery.key == g.key);
  }

  /// What a page is drawn, preloaded and measured from, all one decode: no bigger than the
  /// reader's box for the mode, as the page is never drawn bigger than that. In full when zoomed
  /// in and at Original size.
  ImageProvider _decoded(int i, {bool full = false}) {
    final fit = app.settings.s('reader.fit');
    if (full || viewW == 0 || (!webtoon && fit == 'none')) return image(i);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // In steps, so resizing a window doesn't decode again for every pixel.
    int px(double v) => (v * dpr / 128).ceil() * 128;
    const any = 1 << 20;
    final w = webtoon ? viewW * app.settings.d('reader.maxWidth') / 100 : viewW;
    return BoxImage(image(i),
        width: !webtoon && fit == 'height' ? any : px(w), height: webtoon || fit == 'width' ? any : px(viewH), fit: BoxFit.contain);
  }

  /// A page's size in the file, whatever it was decoded at.
  Size _fileSize(int i, ImageInfo info) => fileSizes[image(i)] ?? Size(info.image.width.toDouble(), info.image.height.toDouble());

  Source get _source => app.sources[widget.gallery.source] ?? (throw SourceException(tr('Source not installed')));

  @override
  void initState() {
    super.initState();
    widget.next?.then((l) => mounted ? setState(() => _next = l) : null, onError: (Object _) {});
    _live++;
    _system();
    app.settings.addListener(_forgetMode);
    app.settings.addListener(_system);
    scroll.addListener(_onScroll);
    // After the first frame: pages below (a series' chapter list) rebuild on change.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      app.history.record(widget.gallery, page);
      if (_shapeWanted) _measureShape();
      _measureAhead();
    });
    HardwareKeyboard.instance.addHandler(_watchCtrl);
  }

  /// Readers open now: a next chapter's starts before the last one's goes.
  static int _live = 0;
  ModalRoute<Object?>? _route;
  bool _leaving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = ModalRoute.of(context);
    if (r == _route) return;
    _route?.animation?.removeStatusListener(_routeMoved);
    _route?.navigator?.userGestureInProgressNotifier.removeListener(_routeMoved);
    _route = r;
    r?.animation?.addStatusListener(_routeMoved);
    r?.navigator?.userGestureInProgressNotifier.addListener(_routeMoved);
  }

  /// The system bars come back as soon as the reader starts to go (Back, the back gesture), so
  /// the page under it shows with room for them instead of jumping when they return.
  void _routeMoved([AnimationStatus? _]) {
    final r = _route;
    if (r == null || !mounted) return;
    final status = r.animation?.status;
    final going = status == AnimationStatus.reverse || status == AnimationStatus.dismissed || (r.isCurrent && (r.navigator?.userGestureInProgress ?? false));
    if (going == _leaving) return;
    _leaving = going;
    if (going) {
      if (_sysBars != true) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      _sysBars = true;
    } else {
      _system(); // the back gesture was let go
    }
  }

  /// System bars, rotation and sleep, as the user set them.
  void _system() {
    final s = app.settings;
    if (_leaving) return;
    final shown = menu || !s.b('reader.fullscreen');
    if (shown != _sysBars) {
      _sysBars = shown;
      SystemChrome.setEnabledSystemUIMode(shown ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
    }
    if (s.s('reader.orientation') != _orientation) {
      _orientation = s.s('reader.orientation');
      SystemChrome.setPreferredOrientations(switch (_orientation) {
        'portrait' => const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown],
        'landscape' => const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
        _ => const [],
      });
    }
    if (s.b('reader.keepAwake') != _awake) {
      _awake = s.b('reader.keepAwake');
      AppWindow.keepAwake(_awake!);
    }
  }

  void _setMenu(bool on) {
    setState(() => menu = on);
    _system();
  }

  bool _watchCtrl(KeyEvent _) {
    final c = HardwareKeyboard.instance.isControlPressed;
    if (c != ctrl && mounted) setState(() => ctrl = c);
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_watchCtrl);
    _route?.animation?.removeStatusListener(_routeMoved);
    _route?.navigator?.userGestureInProgressNotifier.removeListener(_routeMoved);
    app.settings.removeListener(_system);
    app.settings.removeListener(_forgetMode);
    if (madeFullscreen) AppWindow.setFullscreen(false);
    if (_awake ?? false) AppWindow.keepAwake(false);
    if (_orientation != 'auto') SystemChrome.setPreferredOrientations(const []);
    _tapWait?.cancel();
    auto?.cancel();
    pager?.dispose();
    _slide.dispose();
    scroll.dispose();
    // Not under the next chapter's reader, which has its own.
    if (--_live == 0 && _sysBars != true) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // After teardown, since listeners rebuild.
    scheduleMicrotask(app.history.settle);
    super.dispose();
  }

  void _setPage(int p) {
    if (p == page || p < 0 || p >= count) return;
    setState(() => page = p);
    app.history.record(widget.gallery, p, quiet: true);
    _preload();
  }

  void _preload() {
    final n = app.settings.i('reader.preload');
    for (var i = page + 1; i <= page + n && i < count; i++) {
      precacheImage(_decoded(i), context, onError: (_, _) {});
    }
    _measureAhead();
  }

  /// Sizes of the pages around this one before they are shown, so a strip is joined to its
  /// page before it could show alone.
  void _measureAhead() {
    if (!app.settings.b('reader.joinStrips') || webtoon) return;
    // A page and its strip are two images: a few spreads ahead.
    final ahead = math.max(6, 2 * app.settings.i('reader.preload'));
    for (var i = page - 1; i <= page + ahead; i++) {
      if (i < 0 || i >= count || sizes.containsKey(i) || !_measuring.add(i)) continue;
      final stream = _decoded(i).resolve(createLocalImageConfiguration(context));
      late final ImageStreamListener l;
      l = ImageStreamListener((info, _) {
        final size = _fileSize(i, info);
        info.dispose();
        stream.removeListener(l);
        _measuring.remove(i);
        if (mounted) _measured(i, size);
      }, onError: (_, _) {
        stream.removeListener(l);
        _measuring.remove(i);
      });
      stream.addListener(l);
    }
  }

  double _extent(int i) =>
      (viewW * (app.settings.d('reader.maxWidth') / 100) * (heights[i] ?? 1.414) + app.settings.d('reader.gap')) * wz;

  double _offsetOf(int p) {
    var o = 0.0;
    for (var i = 0; i < p; i++) {
      o += _extent(i);
    }
    return o;
  }

  void _onScroll() {
    if (!webtoon || !scroll.hasClients) return;
    final mid = scroll.offset + viewH / 2;
    var o = 0.0;
    for (var i = 0; i < count; i++) {
      o += _extent(i);
      if (o > mid) return _setPage(i);
    }
    _setPage(count - 1);
  }

  void _measured(int i, Size size) {
    final ratio = size.height / size.width;
    if (sizes[i] == size || !mounted) return;
    final before = _extent(i);
    setState(() {
      heights[i] = ratio;
      sizes[i] = size;
      strips = stripsOf(sizes, count);
    });
    // Keep the current view in place when earlier pages resize.
    if (webtoon && i < page && scroll.hasClients) {
      scroll.position.correctBy(_extent(i) - before);
    }
  }

  int _spreadOf(int p) {
    final i = spreads.indexWhere((s) => s.contains(p));
    return i < 0 ? 0 : i;
  }

  void goTo(int p) {
    p = p.clamp(0, count - 1);
    if (webtoon) {
      if (scroll.hasClients) scroll.jumpTo(_offsetOf(p).clamp(0, scroll.position.maxScrollExtent));
      _setPage(p);
    } else {
      pager?.jumpToPage(_spreadOf(p));
    }
  }

  void step(int d) {
    if (webtoon) {
      if (!scroll.hasClients) return;
      // Scrolling past the end shows the bars, which offer the next chapter.
      if (d > 0 && scroll.offset >= scroll.position.maxScrollExtent - 1) return _setMenu(true);
      final to = (scroll.offset + d * viewH * .85).clamp(0.0, scroll.position.maxScrollExtent);
      Motion.scroll(scroll, to, d: Motion.medium);
      return;
    }
    // A tap while the last turn still slides counts from where it was going.
    final i = (_slide.isAnimating && _turnTo != null ? _turnTo! : _spreadOf(page)) + d;
    if (i < 0 || i >= spreads.length) {
      if (d > 0) {
        auto?.cancel();
        auto = null;
        _setMenu(true);
      }
      return;
    }
    _slideTo(i);
  }

  int? _turnTo;
  double _slideFrom = 0, _slideBy = 0;

  /// Page turns slide by jumps, frame by frame: the page view's own slide ignores taps until it
  /// ends, so quick taps on the edge were lost, and a finger touching it stopped it halfway. A tap
  /// meanwhile carries the slide on to the next page.
  late final _slide = AnimationController(vsync: this, duration: Motion.medium)..addListener(_slid);

  void _slideTo(int i) {
    final p = pager;
    if (p == null || !p.hasClients) return;
    _turnTo = i;
    if (!Motion.on) {
      _slide.stop();
      return p.jumpToPage(i);
    }
    final at = p.position.pixels;
    _slideFrom = at;
    _slideBy = i * p.position.viewportDimension - at;
    _slide.forward(from: 0);
  }

  void _slid() {
    final p = pager;
    if (p == null || !p.hasClients) return _slide.stop();
    p.position.jumpTo(_slideFrom + _slideBy * Curves.easeOut.transform(_slide.value));
  }

  void act(String a) {
    switch (a) {
      case 'next':
        step(1);
      case 'prev':
        step(-1);
      case 'first':
        goTo(0);
      case 'last':
        goTo(count - 1);
      case 'menu':
        _setMenu(!menu);
      case 'auto':
        _toggleAuto();
      case 'mode':
        const modes = ['ltr', 'rtl', 'vertical', 'webtoon'];
        _setMode(modes[(modes.indexOf(mode) + 1) % modes.length]);
      case 'fullscreen':
        _fullscreen();
      case 'close':
        Navigator.maybePop(context);
      case 'zoomIn' || 'zoomOut' || 'zoomReset':
        final k = switch (a) { 'zoomIn' => 1.25, 'zoomOut' => 1 / 1.25, _ => 0.0 };
        if (webtoon) {
          _zoomTo(k == 0 ? 1 : wz * k, Offset(viewW / 2, viewH / 2));
        } else {
          _pageZoom.page?.zoomBy(k);
        }
    }
  }

  /// The zoom view of the page on screen, for the zoom keys.
  final _pageZoom = _ZoomTarget();

  Future<void> _fullscreen() async {
    final on = !await AppWindow.isFullscreen();
    madeFullscreen = on;
    await AppWindow.setFullscreen(on);
  }

  /// Wheel turns pages; Ctrl + wheel is left to the zoom viewer.
  void _wheel(PointerSignalEvent e) {
    if (e is PointerScrollEvent && webtoon && ctrl) {
      if (e.scrollDelta.dy != 0) _zoomTo(wz * math.pow(1.1, -e.scrollDelta.dy.sign), e.localPosition);
      return;
    }
    if (e is! PointerScrollEvent || ctrl || zoomed || webtoon) return;
    if (app.settings.s('reader.wheel') != 'page' || app.settings.s('reader.fit') != 'contain') return;
    final d = e.scrollDelta.dy.abs() >= e.scrollDelta.dx.abs() ? e.scrollDelta.dy : e.scrollDelta.dx;
    final now = DateTime.now();
    if (d == 0 || now.difference(lastWheel).inMilliseconds < 160) return;
    lastWheel = now;
    step(d > 0 ? 1 : -1);
  }

  void _hover(PointerHoverEvent e) {
    if (!isDesktop(context) || !app.settings.b('reader.hoverMenu')) return;
    final y = e.localPosition.dy;
    // Wider once shown, so the bars don't flicker at the edge.
    final z = edge ? 90.0 : 36.0;
    final n = y < z || y > viewH - z;
    if (n != edge) setState(() => edge = n);
  }

  void _toggleAuto() {
    setState(() {
      if (auto != null) {
        auto!.cancel();
        auto = null;
      } else {
        auto = Timer.periodic(Duration(seconds: app.settings.i('reader.autoSeconds')), (_) => step(1));
        menu = false;
      }
    });
    _system();
  }

  void _setMode(String m) {
    final keep = page;
    app.settings.pickMode(widget.gallery, m, tall: _tallSeries[widget.gallery.seriesKey]);
    pager?.dispose();
    pager = null;
    setState(() => zoomed = false);
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? goTo(keep) : null);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final vol = app.settings.s('reader.volumeKeys');
    final up = e.logicalKey == LogicalKeyboardKey.audioVolumeUp, down = e.logicalKey == LogicalKeyboardKey.audioVolumeDown;
    if (vol != 'off' && (up || down)) {
      if (e is! KeyUpEvent) step((vol == 'up') == up ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (isModifier(e.logicalKey)) return KeyEventResult.ignored;
    final name = chordOf(e);
    for (final a in readerActions.keys) {
      if (app.settings.keysFor(a).contains(name)) {
        // In right-to-left mode the arrow keys follow the page flow.
        var run = a;
        if (mode == 'rtl' && name.startsWith('Arrow ')) {
          run = switch (a) { 'next' when name == 'Arrow Right' => 'prev', 'prev' when name == 'Arrow Left' => 'next', _ => a };
        }
        act(run);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  String _actionAt(Offset p) {
    final s = app.settings, f = p.dx / viewW, z = s.d('reader.tapZone') / 100;
    return s.s(f < z ? 'reader.tapLeft' : f > 1 - z ? 'reader.tapRight' : 'reader.tapCenter');
  }

  // A page zoomed by touch is being panned, not turned.
  void _tap(TapUpDetails d) => act(zoomed && !isDesktop(context) ? 'menu' : _actionAt(_onScreen(d.globalPosition)));

  /// Where on the reader a tap was: tap zones are the screen's, not a page's, which may be halfway
  /// in while it slides.
  Offset _onScreen(Offset global) => (context.findRenderObject() as RenderBox?)?.globalToLocal(global) ?? global;

  void _fingerDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch) return;
    _fingers[e.pointer] = e.localPosition;
    // Two fingers never scroll or turn pages.
    if (_fingers.length == 2) setState(() {});
  }

  void _fingerUp(PointerEvent e) {
    if (_fingers.remove(e.pointer) == null || _fingers.length != 1) return;
    if (webtoon && (wz - 1).abs() < .06) _zoomTo(1, Offset(viewW / 2, viewH / 2));
    setState(() {});
  }

  void _fingerMove(PointerMoveEvent e) {
    final old = _fingers[e.pointer];
    if (old == null) return;
    if (!webtoon) {
      _fingers[e.pointer] = e.localPosition;
      return;
    }
    if (_fingers.length == 1) {
      _fingers[e.pointer] = e.localPosition;
      if (wz > 1) setState(() => wx = (wx + e.localPosition.dx - old.dx).clamp(viewW - viewW * wz, 0));
      return;
    }
    final other = _fingers.entries.firstWhere((f) => f.key != e.pointer).value;
    final before = (old - other).distance, now = (e.localPosition - other).distance;
    final midOld = (old + other) / 2, mid = (e.localPosition + other) / 2;
    _fingers[e.pointer] = e.localPosition;
    if (before > 1) _zoomTo(wz * now / before, midOld, move: mid - midOld);
  }

  /// Continuous mode: keeps [focal] under the fingers.
  void _zoomTo(double z, Offset focal, {Offset move = Offset.zero}) {
    if (!scroll.hasClients) return;
    // Out to a fifth of the screen's width: a strip that fills a wide window is too big to read.
    z = z.clamp(math.min(1.0, 20 / app.settings.d('reader.maxWidth')), 6.0);
    final k = z / wz;
    final y = (scroll.offset + focal.dy) * k - focal.dy - move.dy;
    setState(() {
      // Narrower than the screen, the strip stays centred.
      wx = z <= 1 ? 0 : ((wx - focal.dx) * k + focal.dx + move.dx).clamp(viewW - viewW * z, 0.0);
      wz = z;
      zoomed = z > 1.01;
    });
    // Zooming in keeps it: a double-tap goes back out to it.
    final key = widget.gallery.seriesKey;
    if (z < .99) {
      _stripZoom[key] = z;
    } else if (z <= 1.01) {
      _stripZoom.remove(key);
    }
    scroll.position.correctPixels(math.max(0, y));
  }

  /// Continuous mode: taps on the sides act at once; in the middle they wait for a double-tap.
  void _stripTap(TapUpDetails d) {
    final level = app.settings.d('reader.doubleTapZoom');
    if (isDesktop(context) || level <= 1) return _tap(d);
    final waits = zoomed || !app.settings.b('reader.fastTaps') || _actionAt(d.localPosition) == 'menu';
    final twice = waits && (_tapWait?.isActive ?? false) && (d.localPosition - _tapPos).distance < kDoubleTapSlop;
    _tapPos = d.localPosition;
    _tapWait?.cancel();
    if (twice) return _zoomTo(zoomed ? _stripZoom[widget.gallery.seriesKey] ?? 1 : level, d.localPosition);
    if (!waits) return _tap(d);
    _tapWait = Timer(doubleTapWindow, () => mounted ? _tap(d) : null);
  }

  Widget _img(int i, BoxFit fit, {double? w, double? h, bool full = false}) => _PageImage(
        key: ValueKey('$i-${retryTick[i] ?? 0}'),
        provider: _decoded(i, full: full),
        fit: fit,
        width: w,
        height: h,
        label: '${i + 1}',
        onSize: (info) => _measured(i, _fileSize(i, info)),
        onRetry: () => setState(() => retryTick[i] = (retryTick[i] ?? 0) + 1),
        elsewhere: widget.pages == null ? elsewhere(widget.gallery, app.sources) : const [],
        onElsewhere: (s) => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(galleryOn(widget.gallery, s), start: i))),
      );

  /// A page and its strips, one under the other, as one picture.
  Widget _stacked(List<int> g, {bool full = false}) {
    final ratios = [for (final i in g) heights[i] ?? .1];
    return AspectRatio(
      aspectRatio: 1 / ratios.fold(0.0, (a, b) => a + b),
      child: Column(children: [
        for (final (k, i) in g.indexed) Expanded(flex: math.max(1, (ratios[k] * 10000).round()), child: _img(i, BoxFit.fill, full: full)),
      ]),
    );
  }

  Widget _spread(List<int> s, {bool active = false}) {
    final fit = app.settings.s('reader.fit'), full = active && zoomed;
    final groups = <List<int>>[];
    for (final i in s) {
      if (groups.isNotEmpty && _joined.contains(i)) {
        groups.last.add(i);
      } else {
        groups.add([i]);
      }
    }
    final order = mode == 'rtl' ? groups.reversed.toList() : groups;
    Size? content;
    final Widget page;
    if (fit != 'contain' && groups.length == 1) {
      final g = groups.single;
      final c = content = _fitSize(g, fit);
      // One gesture system: the zoom view itself moves along a tall or wide page.
      page = SizedBox(
        width: math.max(c.width, viewW),
        height: math.max(c.height, viewH),
        child: Center(child: SizedBox.fromSize(size: c, child: g.length > 1 ? _stacked(g, full: full) : _img(g[0], BoxFit.contain, full: full))),
      );
    } else {
      page = Row(children: [
        for (final g in order)
          Expanded(
            child: Align(
              alignment: order.length == 1
                  ? Alignment.center
                  : g == order.first ? Alignment.centerRight : Alignment.centerLeft,
              child: g.length == 1 ? SizedBox.expand(child: _img(g[0], BoxFit.contain, full: full)) : _stacked(g, full: full),
            ),
          ),
      ]);
    }
    return _Zoom(
      active: active ? _pageZoom : null,
      level: app.settings.d('reader.doubleTapZoom'),
      wheel: ctrl || app.settings.s('reader.wheel') == 'zoom',
      onZoom: (z) => zoomed == z ? null : setState(() => zoomed = z),
      onTap: _tap,
      // Mouse clicks act at once. Double-click only zooms where a click toggles the bars, so fast
      // page turns never zoom.
      fast: isDesktop(context) || app.settings.b('reader.fastTaps') ? (g) => _actionAt(_onScreen(g)) == 'menu' : null,
      wait: !isDesktop(context),
      content: content == null ? null : Size(math.max(content.width, viewW), math.max(content.height, viewH)),
      child: page,
    );
  }

  /// A page's size on screen in a fit other than whole page; before it loads, the screen's.
  Size _fitSize(List<int> g, String fit) {
    final r = g.every(heights.containsKey) ? g.fold(0.0, (a, i) => a + heights[i]!) : null;
    final px = sizes[g.first];
    if (r == null) return Size(viewW, viewH);
    return switch (fit) {
      'width' => Size(viewW, viewW * r),
      'height' => Size(viewH / r, viewH),
      _ => px == null ? Size(viewW, viewH) : Size(px.width, px.width * r),
    };
  }

  /// The page on screen is longer than the screen along the way pages turn: a swipe moves along it.
  bool get _overflows {
    final fit = app.settings.s('reader.fit');
    if (fit == 'contain' || webtoon || spreads.isEmpty) return false;
    final i = _spreadOf(page);
    if (i >= spreads.length || spreads[i].length != 1 && !spreads[i].skip(1).every(_joined.contains)) return false;
    final c = _fitSize(spreads[i], fit);
    return mode == 'vertical' ? c.height > viewH + 1 : c.width > viewW + 1;
  }

  Set<int> get _joined => app.settings.b('reader.joinStrips') ? strips : const {};

  static bool _sameSpreads(List<List<int>> a, List<List<int>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!listEquals(a[i], b[i])) return false;
    }
    return true;
  }

  bool _two(Size view) => switch (app.settings.s('reader.double')) {
        'always' => true,
        'landscape' => view.width > view.height,
        'tablet' => view.width > view.height && isTablet(context),
        _ => false,
      };

  Widget _content() {
    final s = app.settings;
    if (mode != _lastMode) {
      // Also hit when the mode changes in the settings sheet.
      if (_lastMode != null) {
        pager?.dispose();
        pager = null;
        wz = 1;
        wx = 0;
        zoomed = false;
      }
      if (webtoon) wz = _stripZoom[widget.gallery.seriesKey] ?? 1;
      _lastMode = mode;
    }
    if (webtoon) {
      final w = viewW * s.d('reader.maxWidth') / 100 * wz;
      final strip = ListView.builder(
          controller: scroll,
          // Ctrl + wheel zooms.
          physics: _fingers.length > 1 || ctrl ? const NeverScrollableScrollPhysics() : null,
          itemCount: count,
          itemExtentBuilder: (i, _) => i < count ? _extent(i) : null,
          itemBuilder: (_, i) => Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: w, height: _extent(i) - s.d('reader.gap') * wz, child: _img(i, BoxFit.fill, full: zoomed)),
          ),
        );
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapUp: _stripTap,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: viewW * math.max(wz, 1),
            maxWidth: viewW * math.max(wz, 1),
            child: Transform.translate(offset: Offset(wx, 0), child: strip),
          ),
        ),
      );
    }
    final two = _two(Size(viewW, viewH));
    final next = buildSpreads(count, two: two, coverAlone: s.b('reader.coverAlone'), strips: _joined);
    if (!_sameSpreads(next, spreads)) {
      final was = _spreadOf(page);
      spreads = next;
      // Same page view: a new one would jump, mid-swipe too. Moved only if strips joined before
      // this page changed where it is.
      final now = _spreadOf(page);
      final p = pager;
      if (p != null && now != was) {
        WidgetsBinding.instance.addPostFrameCallback((_) => p.hasClients ? p.jumpToPage(now) : null);
      }
    }
    pager ??= PageController(initialPage: _spreadOf(page));
    final pv = PageView.builder(
      key: ValueKey(mode),
      controller: pager,
      scrollDirection: mode == 'vertical' ? Axis.vertical : Axis.horizontal,
      reverse: mode == 'rtl',
      physics: zoomed || ctrl || _fingers.length > 1 || _overflows || (mode == 'vertical' && s.s('reader.wheel') == 'page' && isDesktop(context))
          ? const NeverScrollableScrollPhysics()
          : null,
      itemCount: spreads.length,
      onPageChanged: (i) => _setPage(spreads[i].first),
      itemBuilder: (_, i) => _spread(spreads[i], active: i == _spreadOf(page)),
    );
    // A swipe takes over from a tap's slide.
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        if (n.dragDetails != null) _slide.stop();
        return false;
      },
      child: pv,
    );
  }

  List<Widget> _touchBars(BuildContext context) {
    final s = app.settings, p = Palette(context), text = Theme.of(context).textTheme;
    final bg = p.s.surface.withValues(alpha: .95);
    final shown = (seek ?? page.toDouble()).round();
    // f gets the button's context so its menu opens next to it.
    Widget tool(IconData i, String label, void Function(BuildContext)? f, {bool on = false}) => Expanded(
          child: Builder(builder: (c) => InkWell(
            onTap: f == null ? null : () => f(c),
            child: Opacity(
              opacity: f == null ? .35 : 1,
              child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(i, size: 23, color: on ? p.s.primary : p.s.onSurface),
                const SizedBox(height: 4),
                // Apart from the next tool's label when both fill their width.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
                      style: text.labelSmall?.copyWith(color: on ? p.s.primary : p.muted)),
                ),
              ]),
            ),
            ),
          )),
        );
    void choose(BuildContext at, String key, {void Function(String)? set}) {
      final o = opt(key);
      final now = key == 'reader.mode' ? mode : s.s(key);
      showActions(at, [
        MenuAct.header(o.label),
        for (final e in o.choiceLabels.entries)
          MenuAct(e.value, () => (set ?? (v) => s.set(key, v))(e.key), checked: now == e.key),
      ]);
    }

    final tools = <(IconData, String, String, void Function(BuildContext)?, bool)>[
      (Icons.auto_stories_outlined, tr('Reading mode'), modeShortNames[mode]!, (c) => choose(c, 'reader.mode', set: _setMode), false),
      (
        Icons.fit_screen_outlined,
        tr('Page fit'),
        webtoon ? tr('Fit') : opt('reader.fit').choiceLabels[s.s('reader.fit')]!,
        webtoon ? null : (c) => choose(c, 'reader.fit'),
        false
      ),
      (
        Icons.menu_book_outlined,
        tr('Pages'),
        _two(MediaQuery.sizeOf(context)) ? tr('Two pages') : tr('One page'),
        webtoon ? null : (c) => choose(c, 'reader.double'),
        false
      ),
      (
        switch (s.s('reader.orientation')) {
          'portrait' => Icons.stay_current_portrait,
          'landscape' => Icons.stay_current_landscape,
          _ => Icons.screen_rotation_outlined,
        },
        tr('Rotation'),
        tr('Rotation'),
        (c) => choose(c, 'reader.orientation'),
        s.s('reader.orientation') != 'auto'
      ),
      (
        auto == null ? Icons.play_arrow : Icons.pause,
        auto == null ? tr('Start auto-advance') : tr('Stop auto-advance'),
        auto == null ? tr('Auto') : tr('Stop'),
        (_) => _toggleAuto(),
        auto != null
      ),
    ];
    // Apple's slider only in iOS style: an iPhone set to Android style keeps Material's.
    Widget slider({bool apple = false}) => (apple ? Slider.adaptive : Slider.new)(
          value: shown.toDouble(),
          max: count > 1 ? (count - 1).toDouble() : 1,
          divisions: count > 1 ? count - 1 : 1,
          label: '${shown + 1}',
          onChanged: count < 2 ? null : (v) => setState(() => seek = v),
          // Pages load when the thumb is released, not while dragging.
          onChangeEnd: (v) {
            setState(() => seek = null);
            goTo(v.round());
          },
        );

    if (iosStyle(context)) {
      // As Apple's readers: islands of glass floating over the page (one blur pass for all of
      // them), the title between the back and settings circles, the tools in a capsule with
      // auto-advance in a circle beside it, as the tab bar and its search. Tools are icons, named
      // on a long press and for VoiceOver.
      final pad = MediaQuery.paddingOf(context);
      Widget island(Widget child, {EdgeInsets? padding}) => glass(context, const StadiumBorder(),
          height: Glass.toolbar, padding: padding, shadow: .12, child: Material(type: MaterialType.transparency, child: child));
      Widget toolButton((IconData, String, String, void Function(BuildContext)?, bool) t) {
        final (icon, name, value, f, on) = t;
        return Builder(
          builder: (c) => Semantics(
            value: value == name ? null : value,
            child: IconButton(tooltip: name, icon: Icon(icon, color: on ? p.s.primary : null), onPressed: f == null ? null : () => f(c)),
          ),
        );
      }

      final (rest, autoTool) = (tools.sublist(0, tools.length - 1), tools.last);
      return [
        Positioned.fill(
          child: BackdropGroup(
            child: Stack(children: [
              Positioned(
                top: pad.top + 6,
                left: pad.left + Glass.margin,
                right: pad.right + Glass.margin,
                child: Row(children: [
                  const GlassGroup([BackButton()]),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: glass(
                          context,
                          const StadiumBorder(),
                          height: Glass.control,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          shadow: .12,
                          child: Center(
                            widthFactor: 1,
                            child: Text(displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  GlassGroup([IconButton(tooltip: tr('Reader settings'), icon: const Icon(Icons.tune), onPressed: _sheet)]),
                ]),
              ),
              Positioned(
                bottom: math.max(pad.bottom, Glass.margin),
                left: pad.left + Glass.margin,
                right: pad.right + Glass.margin,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      island(
                        Row(children: [
                          Expanded(
                            child: Directionality(
                              textDirection: mode == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
                              child: slider(apple: true),
                            ),
                          ),
                          // Not muted: under the glass a light page leaves grey too faint.
                          Text(tr('Page {at} of {n}', {'at': shown + 1, 'n': count}), style: text.labelMedium),
                        ]),
                        padding: const EdgeInsets.fromLTRB(8, 0, 18, 0),
                      ),
                      const SizedBox(height: 8),
                      Row(children: [
                        Expanded(
                          child: island(Row(children: [for (final t in rest) Expanded(child: toolButton(t))]), padding: const EdgeInsets.symmetric(horizontal: 4)),
                        ),
                        const SizedBox(width: 10),
                        GlassGroup([toolButton(autoTool)], size: Glass.toolbar),
                      ]),
                    ]),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ];
    }

    return [
      Positioned(
        top: 0, left: 0, right: 0,
        child: Material(
          color: bg,
          child: SafeArea(
            bottom: false,
            child: SizedBox(
              height: 56,
              child: Row(children: [
                const BackButton(),
                Expanded(
                    child: Text(displayName, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.25))),
                IconButton(tooltip: tr('Reader settings'), icon: const Icon(Icons.tune), onPressed: _sheet),
                const SizedBox(width: 4),
              ]),
            ),
          ),
        ),
      ),
      Positioned(
        bottom: 0, left: 0, right: 0,
        child: Material(
          color: bg,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Directionality(
                textDirection: mode == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Row(children: [
                    SizedBox(width: 34, child: Text('${shown + 1}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700))),
                    Expanded(child: slider()),
                    SizedBox(width: 34, child: Text('$count', textAlign: TextAlign.center, style: TextStyle(color: p.muted))),
                  ]),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Row(children: [
                  for (final (icon, _, value, f, on) in tools) tool(icon, value, f, on: on),
                ]),
              ),
            ]),
          ),
        ),
      ),
    ];
  }

  String get displayName => displayTitle(widget.gallery);

  bool get _atEnd => webtoon
      ? page >= count - 1 || (scroll.hasClients && scroll.offset >= scroll.position.maxScrollExtent - 1)
      : spreads.isEmpty ? page >= count - 1 : _spreadOf(page) >= spreads.length - 1;

  Widget _nextChapter(ChapterLink link, double bottom) => Positioned(
        bottom: bottom,
        left: 0,
        right: 0,
        child: SafeArea(
          top: false,
          child: Center(
            child: FilledButton.icon(
              icon: const Icon(Icons.skip_next),
              label: Text(tr('Next: {chapter}', {'chapter': link.label}), maxLines: 1, overflow: TextOverflow.ellipsis),
              onPressed: () => link.open(context),
            ),
          ),
        ),
      );

  /// Applied as they change.
  void _sheet() => showPanel<void>(
        context,
        heightFactor: .62,
        maxWidth: 640,
        handle: true,
        builder: (c) => Padding(
          padding: EdgeInsets.only(top: isTablet(c) ? 16 : 0),
          child: ListenableBuilder(
            listenable: app.settings,
            builder: (c, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
              Section(title: tr('Reader settings'), margin: EdgeInsets.zero, children: [
                for (final o in options)
                  if (o.group == 'Reader' && o.ui != 'desktop') OptTile(o, key: ValueKey(o.key)),
              ]),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (count == 0) {
      return Scaffold(appBar: AppBar(), body: EmptyState(Icons.image_not_supported, tr('No pages')));
    }
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) => Scaffold(
        backgroundColor: Color(app.settings.i('reader.background')),
        body: Focus(
          autofocus: true,
          onKeyEvent: _key,
          child: LayoutBuilder(builder: (context, box) {
            viewW = box.maxWidth;
            viewH = box.maxHeight;
            final turned = webtoon && _lastW > 0 && _lastW != viewW;
            _lastW = viewW;
            if (webtoon && page > 0 && (!scroll.hasClients || turned)) {
              final page = this.page;
              WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? goTo(page) : null);
            }
            return MouseRegion(onHover: _hover, child: Listener(onPointerSignal: _wheel, child: Stack(children: [
              Positioned.fill(
                child: Listener(
                  onPointerDown: _fingerDown,
                  onPointerMove: _fingerMove,
                  onPointerUp: _fingerUp,
                  onPointerCancel: _fingerUp,
                  // Screen readers hear where they are, and a tap brings the controls.
                  child: Semantics(
                    container: true,
                    label: tr('Page {page} of {pages}', {'page': page + 1, 'pages': count}),
                    onTapHint: menu ? tr('Hide the controls') : tr('Show the controls'),
                    onTap: () => act('menu'),
                    child: _content(),
                  ),
                ),
              ),
              if (app.settings.b('reader.pageNumber') && !bars)
                Positioned(
                  bottom: 6, left: 0, right: 0,
                  child: IgnorePointer(
                    child: Text('${page + 1} / $count',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 4), Shadow(blurRadius: 4)])),
                  ),
                ),
              if (bars && !isDesktop(context)) ..._touchBars(context),
              if (bars && _next != null && _atEnd) _nextChapter(_next!, isDesktop(context) ? 64 : 150),
              if (bars && isDesktop(context)) ...[
                Positioned(
                  top: 0, left: 0, right: 0,
                  child: Material(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
                    child: SafeArea(
                      bottom: false,
                      child: Row(children: [
                        const BackButton(),
                        Expanded(child: Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                        MenuButton(Icons.auto_stories_outlined, tr('Reading mode'), label: modeNames[mode], () => [
                              for (final e in modeNames.entries) MenuAct(e.value, () => _setMode(e.key), checked: mode == e.key),
                            ]),
                        MenuButton(Icons.fit_screen_outlined, tr('Page fit'), label: tr('Fit'), () => [
                              for (final e in opt('reader.fit').choiceLabels.entries)
                                MenuAct(e.value, () => app.settings.set('reader.fit', e.key), checked: app.settings.s('reader.fit') == e.key),
                            ]),
                        MenuButton(Icons.chrome_reader_mode_outlined, tr('Two pages'), label: tr('Pages'), () => [
                              for (final e in opt('reader.double').choiceLabels.entries)
                                MenuAct(e.value, () => app.settings.set('reader.double', e.key), checked: app.settings.s('reader.double') == e.key),
                            ]),
                        if (app.settings.b('reader.zoomButtons')) ...[
                          IconButton(tooltip: tr('Zoom out'), icon: const Icon(Icons.zoom_out), onPressed: () => act('zoomOut')),
                          IconButton(tooltip: tr('Zoom in'), icon: const Icon(Icons.zoom_in), onPressed: () => act('zoomIn')),
                        ],
                        IconButton(
                            tooltip: auto == null ? tr('Start auto-advance') : tr('Stop auto-advance'),
                            icon: Icon(auto == null ? Icons.play_arrow : Icons.pause),
                            onPressed: _toggleAuto),
                        if (isDesktop(context))
                          IconButton(tooltip: tr('Full screen (F)'), icon: const Icon(Icons.fullscreen), onPressed: _fullscreen),
                        const SizedBox(width: 8),
                      ]),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0, left: 0, right: 0,
                  child: Material(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
                    child: SafeArea(
                      top: false,
                      child: Row(children: [
                        const SizedBox(width: 8),
                        IconButton(tooltip: tr('Previous'), icon: const Icon(Icons.chevron_left), onPressed: () => step(mode == 'rtl' ? 1 : -1)),
                        Text('${page + 1} / $count', style: const TextStyle(fontWeight: FontWeight.w600)),
                        IconButton(tooltip: tr('Next'), icon: const Icon(Icons.chevron_right), onPressed: () => step(mode == 'rtl' ? -1 : 1)),
                        Expanded(
                          child: Directionality(
                            textDirection: mode == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
                            child: Slider(
                              value: page.toDouble(),
                              max: count > 1 ? (count - 1).toDouble() : 1,
                              divisions: count > 1 ? count - 1 : 1,
                              label: '${page + 1}',
                              onChanged: (v) => goTo(v.round()),
                            ),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ],
            ])));
          }),
        ),
      ),
    );
  }
}

class _PageImage extends StatefulWidget {
  final ImageProvider provider;
  final BoxFit fit;
  final double? width, height;
  final String label;
  final void Function(ImageInfo info) onSize;
  final VoidCallback onRetry;

  /// Sources with the same gallery, offered when this one doesn't have it.
  final List<Source> elsewhere;
  final void Function(Source) onElsewhere;
  const _PageImage(
      {super.key,
      required this.provider,
      required this.fit,
      this.width,
      this.height,
      required this.label,
      required this.onSize,
      required this.onRetry,
      this.elsewhere = const [],
      required this.onElsewhere});
  @override
  State<_PageImage> createState() => _PageImageState();
}

class _PageImageState extends State<_PageImage> {
  ImageStream? _stream;
  bool _drawn = false;
  late final _listener = ImageStreamListener((i, _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onSize(i);
      i.dispose();
    });
  }, onError: (_, _) {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream?.removeListener(_listener);
    _stream = widget.provider.resolve(createLocalImageConfiguration(context))..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
        image: widget.provider,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        // Switching to the sharp copy when zooming starts over at no frame, while the old
        // picture stays: only the first load shows the spinner.
        frameBuilder: (_, child, frame, sync) => (_drawn |= frame != null || sync)
            ? child
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Spinner(),
                    const SizedBox(height: 10),
                    Text(widget.label, style: const TextStyle(color: Colors.white60)),
                  ]),
                ),
              ),
        errorBuilder: (_, e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(tr('Page {page}: {error}', {'page': widget.label, 'error': e}), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)),
              const SizedBox(height: 8),
              Wrap(alignment: WrapAlignment.center, spacing: Gaps.min, runSpacing: Gaps.min, children: [
                if (e is SourceException && e.code == 'notFound')
                  for (final s in widget.elsewhere)
                    FilledButton(onPressed: () => widget.onElsewhere(s), child: Text(tr('Open in {site}', {'site': s.name}))),
                FilledButton.tonal(onPressed: widget.onRetry, child: Text(tr('Retry'))),
              ]),
            ]),
          ),
        ),
      );
}

/// How long a tap waits to become a double-tap.
const doubleTapWindow = Duration(milliseconds: 260);

/// Which page's zoom view the zoom keys move: the one on screen.
class _ZoomTarget {
  _ZoomState? page;
}

class _Zoom extends StatefulWidget {
  final _ZoomTarget? active;
  final Widget child;
  final double level;
  final bool wheel;
  final void Function(bool) onZoom;
  final void Function(TapUpDetails) onTap;
  final bool Function(Offset)? fast; // where a double click zooms, given a global position
  final bool wait; // hold taps there until they can't become one
  final Size? content; // a page bigger than the screen, moved by the zoom view; null: the screen
  const _Zoom({this.active, this.fast, this.wait = false, this.content, required this.child, required this.level, required this.wheel, required this.onZoom, required this.onTap});
  @override
  State<_Zoom> createState() => _ZoomState();
}

class _ZoomState extends State<_Zoom> {
  final t = TransformationController();
  Offset at = Offset.zero;
  bool z = false;

  @override
  void initState() {
    super.initState();
    t.addListener(() {
      final n = t.value.getMaxScaleOnAxis() > 1.01;
      if (n != z) {
        setState(() => z = n);
        widget.onZoom(n);
      }
    });
  }

  @override
  void dispose() {
    if (widget.active?.page == this) widget.active!.page = null;
    pending?.cancel();
    t.dispose();
    super.dispose();
  }

  /// Zooms by [k] around the middle of the screen, kept inside the page; 0 goes back to the fit.
  void zoomBy(double k) {
    final view = context.size ?? Size.zero, c = widget.content ?? view, mid = view.center(Offset.zero);
    final s = t.value.getMaxScaleOnAxis(), n = k == 0 ? 1.0 : (s * k).clamp(1.0, 8.0);
    final p = t.toScene(mid);
    t.value = Matrix4.identity()
      ..translateByDouble((mid.dx - p.dx * n).clamp(math.min(0.0, view.width - c.width * n), 0.0),
          (mid.dy - p.dy * n).clamp(math.min(0.0, view.height - c.height * n), 0.0), 0, 1)
      ..scaleByDouble(n, n, n, 1);
  }

  DateTime lastTap = DateTime(0);
  Timer? pending;

  void _fastTap(TapUpDetails d) {
    if (widget.wait) {
      final waits = widget.level > 1 && (z || widget.fast!(d.globalPosition));
      final twice = waits && (pending?.isActive ?? false) && (d.localPosition - at).distance < kDoubleTapSlop;
      at = d.localPosition;
      pending?.cancel();
      if (twice) return _double();
      if (!waits) return widget.onTap(d);
      pending = Timer(doubleTapWindow, () => mounted ? widget.onTap(d) : null);
      return;
    }
    final now = DateTime.now();
    final twice = widget.level > 1 &&
        widget.fast!(d.globalPosition) &&
        now.difference(lastTap) < kDoubleTapTimeout &&
        (d.localPosition - at).distance < kDoubleTapSlop;
    lastTap = twice ? DateTime(0) : now;
    at = d.localPosition;
    if (twice) _double();
    widget.onTap(d); // the second toggle puts the bars back
  }

  void _double() {
    final view = context.size ?? Size.zero, c = widget.content ?? view;
    final p = t.toScene(at);
    if (z) {
      // Back to scale 1 with the same spot under the finger, kept inside the page.
      t.value = Matrix4.translationValues(
          (at.dx - p.dx).clamp(math.min(0.0, view.width - c.width), 0.0), (at.dy - p.dy).clamp(math.min(0.0, view.height - c.height), 0.0), 0);
      return;
    }
    final l = widget.level;
    t.value = Matrix4.identity()
      ..translateByDouble(at.dx - p.dx * l, at.dy - p.dy * l, 0, 1)
      ..scaleByDouble(l, l, l, 1);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.active != null) widget.active!.page = this;
    return _gestures();
  }

  Widget _gestures() => GestureDetector(
        // The reader's page area speaks for it.
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTapUp: widget.fast != null ? _fastTap : widget.onTap,
        onDoubleTapDown: widget.level > 1 && widget.fast == null ? (d) => at = d.localPosition : null,
        onDoubleTap: widget.level > 1 && widget.fast == null ? _double : null,
        child: InteractiveViewer(
          transformationController: t,
          constrained: widget.content == null,
          minScale: 1,
          maxScale: 8,
          // A huge factor turns the wheel off while pinch still works.
          scaleFactor: widget.wheel ? 300 : 1e12,
          panEnabled: z || widget.content != null,
          child: widget.child,
        ),
      );
}
