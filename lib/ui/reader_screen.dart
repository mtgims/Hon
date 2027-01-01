import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderMetaData;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/library.dart';
import '../core/local_pages.dart';
import '../core/naming.dart';
import '../core/models.dart';
import '../core/page_glow.dart';
import '../core/page_trim.dart';
import '../core/reader_session.dart';
import '../core/reading.dart';
import '../core/reading_mode.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../platform/binding.dart' show HonImageCache;
import '../platform/save_file.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'feed.dart' show checkSourceOf, openCheckButton;
import 'gallery_card.dart' show coverKey, displayTitle, leftAt, offerUndo;
import 'settings_screen.dart' show OptList, OptTile, readerActions;
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';
import 'page_look.dart';
import 'picked_series.dart' show CoverAccent;
import 'reader_clock.dart';
import 'reader_chapters.dart';
import 'reader_glow.dart';
import 'reader_page.dart';

part 'reader_strip.dart';
part 'reader_pager.dart';
part 'reader_bars.dart';
part 'reader_menu.dart';

Map<String, String> get modeNames => opt('reader.mode').choiceLabels;

/// For the reader's toolbar, where a label gets two short lines.
Map<String, String> get modeShortNames => {
      ...modeNames,
      'ltr': tr('Left to right', const {}, 'short'),
      'rtl': tr('Right to left', const {}, 'short'),
      'webtoon': tr('Continuous'),
    };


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
    WidgetsBinding.instance.addPostFrameCallback((_) => nav.readerOpening.value = false);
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

  void _retry() {
    setState(() => error = null);
    _start();
  }

  @override
  Widget build(BuildContext context) => reader ?? Watch(on: [app.settings.part('reader.background')], builder: (context, _) => _loading(context));

  Widget _loading(BuildContext context) {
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
                  if (checkSourceOf(e) case final id?)
                    openCheckButton(id, _retry)
                  else
                    FilledButton.tonal(onPressed: _retry, child: Text(tr('Retry'))),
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
  final double? within; // how far down that page, in continuous scroll

  /// Finds the chapters before and after, so reading runs on from one into the next.
  final FindNeighbour? chapters;

  /// Looks past the last chapter.
  final FindEnding? ending;
  const ReaderScreen(this.gallery, {super.key, this.pages, this.start = 0, this.within, this.chapters, this.ending});
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

/// What the reader's parts share: the strip, the pages that turn and the bars each work from it.
abstract class _ReaderBase extends State<ReaderScreen> with TickerProviderStateMixin {
  late Reading reading;
  ReadChapter get chapter => reading.chapter;
  int get page => reading.page;
  int get count => reading.chapter.count;

  bool menu = false, zoomed = false, edge = false, ctrl = false;

  /// Pages are drawn from their full size: zoomed in, once the zoom is there. A page decoded on
  /// the way would hold up its frames.
  bool sharp = false;
  bool get bars => menu || edge || panelOpen;

  /// On computers: the reader's settings, the pages' look and the chapters, one of them at a time over the page.
  bool settingsOpen = false, listOpen = false, lookOpen = false;
  bool get panelOpen => (settingsOpen || lookOpen) && isDesktop(context) || _listOver;

  /// The wheel turned over a panel.
  bool wheelTaken = false;
  final settingsFocus = FocusNode();

  /// Auto-advance is on.
  bool auto = false;
  double viewW = 0, viewH = 0;

  /// Touches on the page.
  final fingers = <int, Offset>{};

  // Read in scroll and gesture handlers: worked out again only when a setting changes.
  String? _mode;
  String get mode => _mode ??= app.settings.modeFor(widget.gallery, tall: chapter.session.tall);
  bool get webtoon => mode == 'webtoon';
  String get fit => app.settings.fitFor(widget.gallery);

  Color get background => Color(app.settings.i('reader.background'));

  Widget _shaded(Widget child) => switch (readerColors(app.settings)) { final f? => ColorFiltered(colorFilter: f, child: child), null => child };

  /// A chapter of a series, whose others can be read from here.
  bool get _ofSeries => widget.chapters != null;

  /// The chapters stay beside the page, which makes room.
  bool get _listKept => _ofSeries && app.settings.b('reader.chaptersOpen') && ReaderChapters.fits(context);
  bool get _listOver => listOpen && !_listKept && ReaderChapters.fits(context);

  bool get glowing => app.settings.b('reader.glow');
  late final glows = Glows(this,
      page: image, tone: (c) => (light: background.computeLuminance() > .5, tint: app.coverColors.known(_coverOf(c.gallery)).$2));

  static LibraryItem? _savedOf(Gallery g) => app.library.byKey[g.seriesKey] ?? app.library.seriesHolding(g.key);
  static String _coverOf(Gallery g) => coverKey(g, _savedOf(g));

  /// Bars and panels in the color of the title's cover; the page stays out of it.
  Widget accented(WidgetBuilder builder) => ListenableBuilder(
      listenable: app.settings,
      builder: (_, _) {
        final bars = Builder(builder: builder), g = chapter.gallery;
        return app.settings.b('reader.accent') ? CoverAccent(g, item: _savedOf(g), child: bars) : bars;
      });

  ImageProvider image(ReadChapter c, int i);

  void act(String a);
  void step(int d, {bool held = false});

  /// Several pages at once; from the chapter's first or last page, into the one beside it.
  void skip(int d);
  Future<void> _skipChapter(int d);

  /// Reading goes on: bars brought up by hand go.
  void _readOn();
  void jumpTo(int p);
  void jumpBack();
  void _setMenu(bool on);
  void _setMode(String m);
  bool get paired;
  void _shiftPages();
  void _toggleAuto();
  void _showSettings(bool on);
  void _showLook(bool on);
  void _toggleList();
  void _keepList();
  void _closePanels();
  Future<void> _readChapter(Gallery series, ChapterEntry e, Spot? at);
  Future<void> _pickChapter();
  void _stopAuto();

  /// [page] is loaded anew.
  void forgetPage(AppImage page);

  /// Whether the page can be read: loaded, or failed for good.
  bool _pageThere(ReadChapter c, int i);
  Future<void> _fullscreen();
  void _tap(TapUpDetails d, {VoidCallback? zoom});
  void _zoomedTo(bool on, {bool moving = false});
  Widget _img(ReadChapter c, int i, BoxFit fit, {bool full = false, Alignment alignment = Alignment.center});
  bool _two(Size view);
  Widget _gapView(GapSlot g) => _shaded(ChapterGap(reading, g, background: background));
}

class _ReaderScreenState extends _ReaderBase with _StripView, _PagerView, _ReaderBars, _PageMenu {
  bool madeFullscreen = false;
  DateTime lastWheel = DateTime(0);
  bool? _sysBars;
  String _orientation = '';
  bool? _awake;

  /// The room the system's bars will take, known while they're hidden: Hon's bars leave it from the
  /// start instead of moving when the system's come in.
  EdgeInsets _barRoom = EdgeInsets.zero;
  Size? _roomFor;

  Future<void> _askBarRoom(Size view) async {
    if (view == _roomFor) return;
    _roomFor = view;
    final room = await AppWindow.barRoom();
    if (mounted && room != null && room != _barRoom) setState(() => _barRoom = room);
  }

  MediaQueryData _withBarRoom(MediaQueryData m) {
    final r = _barRoom / m.devicePixelRatio, p = m.padding;
    return m.copyWith(
        padding: EdgeInsets.fromLTRB(math.max(p.left, r.left), math.max(p.top, r.top), math.max(p.right, r.right), math.max(p.bottom, r.bottom)));
  }
  final retryTick = <String, int>{};

  Reading _open() => Reading((gallery: widget.gallery, pages: widget.pages),
      start: widget.start,
      within: widget.within,
      find: widget.chapters,
      ending: widget.ending,
      record: (g, page, {within, quiet = false}) {
        app.history.record(g, page, within: within, quiet: quiet);
        app.readAhead.at(g, page);
      },
      sizeOf: (c, i) => fileSizes[image(c, i)],
      codeOf: (g) => app.sources[g.source]?.codeId,
      seen: _pageThere,
      runOn: () => app.settings.b('reader.runOn'))
    ..onPrepended = _prepended
    ..onReplaced = _replaced
    ..addListener(_moved);

  /// Not known as manhwa and nothing picked: the opening page's shape decides. It is measured as
  /// it loads, so the mode changes before that page shows.
  bool get _shapeWanted =>
      chapter.session.tall == null &&
      app.settings.ownMode(widget.gallery) == null &&
      !app.settings.readsAsStrip(widget.gallery);

  void _measureShape() {
    final c = chapter, i = page, key = c.session.seriesKey, stream = _decoded(c, i).resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener l;
    void decided(void Function() how) {
      stream.removeListener(l);
      if (c.session.seriesKey == key) how();
      if (mounted) setState(() => _mode = null);
    }

    l = ImageStreamListener((info, _) {
      final size = _fileSize(c, i, info);
      info.dispose();
      decided(() => c.session.decideShape(size));
    }, onError: (_, _) => decided(() => c.session.tall = false));
    stream.addListener(l);
  }

  void _forgetMode() => _mode = null;

  @override
  void didUpdateWidget(ReaderScreen old) {
    super.didUpdateWidget(old);
    if (old.gallery.key == widget.gallery.key) return;
    reading
      ..recordWithin()
      ..dispose();
    reading = _open();
    _cueLast = chapter;
    _mode = null;
    if (_shapeWanted) WidgetsBinding.instance.addPostFrameCallback((_) => mounted && _shapeWanted ? _measureShape() : null);
  }

  @override
  ImageProvider image(ReadChapter c, int i) {
    if (c.pages != null) return pageImage(c.pages![i]);
    final g = c.gallery;
    return AppImage(ImageCacheDisk.pageKey(g, i), (attempt) => _source(g).pageUrl(g, i, attempt: attempt),
        fix: (u, b) => _source(g).fixPage(u, b), check: () => _source(g).listedPageUrl(g, i), source: g.source, by: c.codeId, stop: c.stop);
  }

  /// What a page is drawn, preloaded and measured from, all one decode: no bigger than the
  /// reader's box for the mode, as the page is never drawn bigger than that. In full when zoomed
  /// in and at Original size.
  ImageProvider _decoded(ReadChapter c, int i, {bool full = false}) {
    final fit = this.fit;
    const any = 1 << 20;
    if (full || viewW == 0 || (!webtoon && fit == 'none')) return BoxImage(image(c, i), width: any, height: any, fit: BoxFit.contain, page: true, pieces: true);
    // In steps, so resizing a window doesn't decode again for every pixel.
    int px(double v) => (v * _dpr / 128).ceil() * 128;
    final w = webtoon ? stripWidth(c, i) : viewW, cut = c.session.cutOf(i);
    return BoxImage(image(c, i),
        width: !webtoon && fit == 'height' ? any : px(w / (1 - cut.left - cut.right)),
        height: webtoon || fit == 'width' ? any : px(viewH / (1 - cut.top - cut.bottom)), fit: BoxFit.contain, page: true, pieces: true);
  }

  /// A page's size in the file, whatever it was decoded at.
  Size _fileSize(ReadChapter c, int i, ImageInfo info) => fileSizes[image(c, i)] ?? Size(info.image.width.toDouble(), info.image.height.toDouble());

  Source _source(Gallery g) => app.sources[g.source] ?? (throw SourceException(tr('Source not installed')));

  @override
  void initState() {
    super.initState();
    reading = _open();
    _cueLast = chapter;
    _live++;
    _keepPages(true);
    _system();
    _flow = createTicker(_flowed);
    app.settings.addListener(_forgetMode);
    app.settings.addListener(_runAuto);
    app.settings.addListener(_system);
    scroll.addListener(_onScroll);
    // After the first frame: pages below (a series' chapter list) rebuild on change.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      LastShown.drop();
      reading.recordNow();
      if (_shapeWanted) _measureShape();
      _measureAhead();
    });
    HardwareKeyboard.instance.addHandler(_watchCtrl);
  }

  /// Readers open now: a next chapter's starts before the last one's goes.
  static int _live = 0;

  static void _keepPages(bool on) {
    if (PaintingBinding.instance.imageCache case final HonImageCache cache) cache.reading = on;
  }
  ModalRoute<Object?>? _route;
  ScaffoldMessengerState? _says;
  bool _leaving = false;
  double _dpr = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = MediaQuery.devicePixelRatioOf(context);
    _says = ScaffoldMessenger.maybeOf(context);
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

  @override
  void _setMenu(bool on) {
    setState(() => menu = on);
    _runAuto();
    _system();
  }

  bool _watchCtrl(KeyEvent _) {
    final c = HardwareKeyboard.instance.isControlPressed;
    if (c != ctrl && mounted) setState(() => ctrl = c);
    return false;
  }

  @override
  void deactivate() {
    LastShown.keep([for (final (c, i) in webtoon ? stripShown() : pagerShown()) _decoded(c, i)]);
    super.deactivate();
  }

  @override
  void dispose() {
    reading.dispose();
    HardwareKeyboard.instance.removeHandler(_watchCtrl);
    _route?.animation?.removeStatusListener(_routeMoved);
    _route?.navigator?.userGestureInProgressNotifier.removeListener(_routeMoved);
    app.settings.removeListener(_system);
    _rests?.cancel();
    _resting.dispose();
    app.settings.removeListener(_forgetMode);
    app.settings.removeListener(_runAuto);
    if (madeFullscreen) AppWindow.setFullscreen(false);
    if (_awake ?? false) AppWindow.keepAwake(false);
    if (_orientation != 'auto') SystemChrome.setPreferredOrientations(const []);
    _turns?.cancel();
    _flow.dispose();
    _keys.dispose();
    settingsFocus.dispose();
    _tapWait?.cancel();
    for (final (stream, held) in _ahead.values) {
      stream.removeListener(held);
    }
    disposeStrip();
    disposePager();
    glows.dispose();
    // Not under the next chapter's reader, which has its own.
    final last = --_live == 0, says = _says;
    if (last) _keepPages(false);
    if (last && _sysBars != true) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // After teardown, since listeners rebuild.
    final left = reading;
    scheduleMicrotask(() {
      left.recordWithin();
      app.history.settle();
      final gone = last ? app.readAhead.closed(left.chapter.gallery.seriesKey) : null;
      if (gone != null && says != null && says.mounted) offerUndo(says, gone, plural(gone.items.length, 'Deleted 1 read chapter', 'Deleted {n} read chapters'));
    });
    super.dispose();
  }

  /// The reader moved (to another page, chapter or gap), or a chapter around it came or went.
  void _moved() {
    if (!mounted) return;
    cueChapter();
    setState(() {});
    _preload();
  }

  /// Chapters came in front: the view stays on what it showed.
  void _prepended(int slots) => webtoon ? stripPrepended(slots) : pagerPrepended(slots);

  void _replaced() {
    // The strip still scrolled as for the chapters before isn't being read there.
    if (webtoon) _placing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      webtoon ? stripToReading() : pagerToReading();
      _measureAhead();
    });
  }

  /// What was asked for last: a chapter that comes after another was, or after the list was closed,
  /// isn't shown.
  Object? _wanted;

  @override
  Future<void> _pickChapter() async {
    final mine = _wanted = Object();
    await showListPanel<void>(
      context,
      builder: (panel, scroll) => ListenableBuilder(
        listenable: reading,
        builder: (_, _) => ReaderChapterList(chapter.gallery, scroll: scroll, onRead: _readChapter, onShown: () {
          Navigator.pop(panel);
          _setMenu(false);
        }),
      ),
    );
    if (mounted && (identical(_wanted, mine) || _wanted is ChapterEntry)) _wanted = null;
  }

  /// To the chapter after ([d] 1) or before (-1), without reading this one to its end. One read to
  /// its end opens at its start.
  @override
  Future<void> _skipChapter(int d) async {
    final find = widget.chapters, mine = _wanted = Object();
    if (find == null) return;
    final from = chapter.gallery;
    try {
      final next = await find(from, d);
      if (!mounted || !identical(_wanted, mine)) return;
      if (next == null) return toast(context, d > 0 ? tr('No next chapter') : tr('No previous chapter'));
      final c = await next.load();
      if (mounted && identical(_wanted, mine)) _show(c, next.label, app.history.finished(c.gallery) ? chapterStart : leftAt(c.gallery));
    } on Exception catch (e) {
      if (mounted && identical(_wanted, mine)) toast(context, '$e');
    }
  }

  /// Another chapter of the series, picked from its list. The last one picked wins.
  @override
  Future<void> _readChapter(Gallery series, ChapterEntry e, Spot? at) async {
    _wanted = e;
    if (e.gallery.key == chapter.gallery.key) return at == chapterStart ? jumpTo(0) : null;
    final c = await app.readingOn.pages(series, e);
    if (!mounted || !identical(_wanted, e)) return;
    _show(c, e.chapter.label, at ?? leftAt(e.gallery));
  }

  void _show(ChapterPages c, String label, Spot spot) {
    pageZoom.forget();
    setState(() => zoomed = sharp = false);
    reading.goTo(c, label: label, start: spot.page, within: spot.within);
  }

  /// Pages decoded before they show, held until the reader moves away from them: the image cache
  /// alone has room for only a few.
  final _ahead = <ImageProvider, (ImageStream, ImageStreamListener)>{};

  void _preload() {
    final want = {for (final (c, i) in reading.near(app.settings.i('reader.preload'))) if (_cutKnown(c, i)) _decoded(c, i): (c, i)};
    _ahead.removeWhere((provider, held) {
      if (want.containsKey(provider)) return false;
      held.$1.removeListener(held.$2);
      return true;
    });
    final config = createLocalImageConfiguration(context);
    for (final MapEntry(key: provider, value: (c, i)) in want.entries) {
      if (_ahead.containsKey(provider)) continue;
      final stream = provider.resolve(config), held = ImageStreamListener((info, _) {
        final size = _fileSize(c, i, info);
        info.dispose();
        _measured(c, i, size);
      }, onError: (_, _) => _failedAt(c, i));
      stream.addListener(held);
      _ahead[provider] = (stream, held);
    }
    _measureAhead();
  }

  /// Sizes of the pages around this one before they are shown, so a strip is joined to its
  /// page before it could show alone, and a wide drawing never shows as half of a pair.
  void _measureAhead() {
    if (webtoon || !(app.settings.b('reader.joinStrips') || _two(Size(viewW, viewH)))) return;
    final c = chapter;
    for (final i in c.session.toMeasure(app.settings.i('reader.preload'))) {
      final stream = _decoded(c, i).resolve(createLocalImageConfiguration(context));
      late final ImageStreamListener l;
      l = ImageStreamListener((info, _) {
        final size = _fileSize(c, i, info);
        info.dispose();
        stream.removeListener(l);
        c.session.measureDone(i);
        if (mounted) _measured(c, i, size);
      }, onError: (_, _) {
        stream.removeListener(l);
        c.session.measureDone(i);
      });
      stream.addListener(l);
    }
  }

  /// Whether what is left out of a page is known, or nothing is; else its borders are looked for.
  bool _cutKnown(ReadChapter c, int i) {
    final s = c.session;
    if (!s.trim || s.cuts.containsKey(i)) return true;
    if (pageCuts[image(c, i)] case final cut?) {
      s.cuts[i] = cut;
      return true;
    }
    unawaited(_findCut(c, i));
    return false;
  }

  /// Pages whose borders are being looked for, and those that couldn't be had for it.
  final _cutting = <String>{}, _uncut = <String>{};

  Future<void> _findCut(ReadChapter c, int i) async {
    final key = ImageCacheDisk.pageKey(c.gallery, i);
    if (_uncut.contains(key) || !_cutting.add(key)) return;
    final page = image(c, i);
    final colors = await colorsOfPage(page, trimWidth);
    final cut = colors == null ? null : await findBorder(colors);
    if (!mounted) return;
    _cutting.remove(key);
    if (cut == null) {
      _uncut.add(key);
      return _failedAt(c, i);
    }
    pageCuts[page] = cut;
    if (pageCuts.length > 4000) pageCuts.remove(pageCuts.keys.first);
    setState(() => c.session.cuts[i] = cut);
    if (fileSizes[page] case final size?) _measured(c, i, size);
    _preload();
  }

  void _forgetCut(String key) {
    _uncut.remove(key);
    for (final c in reading.chapters) {
      c.session.cuts.removeWhere((i, _) => ImageCacheDisk.pageKey(c.gallery, i) == key);
    }
  }

  void _measured(ReadChapter c, int i, Size size) {
    if (!mounted || !reading.chapters.contains(c)) return;
    if (!c.session.heights.containsKey(i) && !_cutKnown(c, i)) {
      // Here now, if it couldn't be had before.
      if (_uncut.remove(ImageCacheDisk.pageKey(c.gallery, i))) unawaited(_findCut(c, i));
      return;
    }
    final before = webtoon ? stripPlace : null;
    if (!reading.measured(c, i, size)) return;
    setState(() {});
    if (before != null) stripResized(before);
    reading.arrived(c, i);
  }

  @override
  void jumpTo(int p) {
    reading.jumpTo(p);
    webtoon ? stripToReading() : pagerToReading();
  }

  @override
  void jumpBack() {
    reading.jumpBack();
    webtoon ? stripToReading() : pagerToReading();
  }

  DateTime _heldStep = DateTime(0);

  /// [held]: a key kept down, which turns one page after the other and stops where the chapter does.
  @override
  void step(int d, {bool held = false}) {
    if (held) {
      final now = DateTime.now();
      if (now.difference(_heldStep) < Motion.medium) return;
      _heldStep = now;
    }
    webtoon ? stripStep(d, held: held) : pagerStep(d, held: held);
  }

  @override
  void _readOn() {
    if (menu && !panelOpen && app.settings.b('reader.barsGo')) _setMenu(false);
  }

  /// A page turned on the page itself or with a key, not with the bars' own buttons.
  void _turn(int d, {bool held = false}) {
    _readOn();
    step(d, held: held);
  }

  @override
  void skip(int d) {
    if (reading.gap != null || (d > 0 ? page >= count - 1 : page <= 0)) return step(d);
    jumpTo(page + d * app.settings.i('reader.skip'));
  }

  @override
  void act(String a) {
    switch (a) {
      case 'next':
        _turn(1);
      case 'prev':
        _turn(-1);
      case 'first':
        jumpTo(0);
      case 'last':
        jumpTo(count - 1);
      case 'skipNext':
        skip(1);
      case 'skipPrev':
        skip(-1);
      case 'nextChapter':
        unawaited(_skipChapter(1));
      case 'prevChapter':
        unawaited(_skipChapter(-1));
      case 'pageMenu':
        _pageMenu();
      case 'menu':
        _setMenu(!menu);
      case 'auto':
        _toggleAuto();
      case 'mode':
        const modes = ['ltr', 'rtl', 'vertical', 'webtoon'];
        _setMode(modes[(modes.indexOf(mode) + 1) % modes.length]);
      case 'shift':
        _shiftPages();
      case 'fullscreen':
        _fullscreen();
      case 'close':
        Navigator.maybePop(context);
      case 'zoomIn' || 'zoomOut' || 'zoomReset':
        final k = switch (a) { 'zoomIn' => 1.25, 'zoomOut' => 1 / 1.25, _ => 0.0 };
        if (webtoon) {
          stripZoomBy(k);
        } else {
          pageZoom.page?.zoomBy(k);
        }
    }
  }

  @override
  Future<void> _fullscreen() async {
    final on = !await AppWindow.isFullscreen();
    madeFullscreen = on;
    await AppWindow.setFullscreen(on);
  }

  /// Wheel turns pages; Ctrl + wheel is left to the zoom viewer.
  void _wheel(PointerSignalEvent e) {
    if (wheelTaken) {
      wheelTaken = false;
      return;
    }
    if (e is PointerScrollEvent && webtoon && ctrl) {
      if (e.scrollDelta.dy != 0) stripZoomTo(wz * math.pow(1.1, -e.scrollDelta.dy.sign), e.localPosition);
      return;
    }
    if (e is PointerScrollEvent && webtoon && stripCanGo(e.scrollDelta.dy)) _readOn();
    if (e is! PointerScrollEvent || ctrl || webtoon) return;
    if (app.settings.s('reader.wheel') != 'page') return;
    final d = e.scrollDelta.dy.abs() >= e.scrollDelta.dx.abs() ? e.scrollDelta.dy : e.scrollDelta.dx;
    if (d == 0) return;
    final now = DateTime.now(), since = now.difference(lastWheel).inMilliseconds, zoom = pageZoom.page;
    if (zoom != null && zoom.big) {
      // The wheel has to rest at the page's end before it turns it, or a fast one skips pages.
      lastWheel = now;
      if (zoom.wheelBy(d) || since < 250) return;
    } else if (since < 160) {
      return;
    }
    lastWheel = now;
    _turn(d > 0 ? 1 : -1);
  }

  /// The mouse has rested on the page a while.
  final _resting = ValueNotifier(false);
  Timer? _rests;
  Offset? _mouseAt;

  void _mouseMoved(Offset? at) {
    if (at != null && at == _mouseAt) return;
    _mouseAt = at;
    _resting.value = false;
    _rests?.cancel();
    if (at != null) _rests = Timer(const Duration(milliseconds: 2500), () => _resting.value = true);
  }

  void _hover(PointerHoverEvent e) {
    _mouseMoved(e.position);
    if (!isDesktop(context) || !app.settings.b('reader.hoverMenu')) return;
    final y = e.localPosition.dy;
    // Wider once shown, so the bars don't flicker at the edge.
    final z = edge ? 90.0 : 36.0;
    final n = y < z || y > viewH - z;
    if (n != edge) setState(() => edge = n);
  }

  @override
  void _toggleAuto() {
    setState(() {
      auto = !auto;
      if (auto) menu = false;
    });
    _runAuto();
    _system();
  }

  @override
  void _stopAuto() {
    auto = false;
    _runAuto();
  }

  // Auto-advance turns pages by the clock; a strip it scrolls all along.
  Timer? _turns;
  int? _turnsEvery;
  late final Ticker _flow;
  Duration? _flowedTo;

  /// Starts and stops what auto-advance runs on, as it is now.
  void _runAuto() {
    if (!mounted) return;
    final smooth = auto && webtoon && Motion.on && app.settings.b('reader.autoSmooth');
    final every = auto && !smooth ? app.settings.i('reader.autoSeconds') : null;
    if (every != _turnsEvery) {
      _turnsEvery = every;
      _turns?.cancel();
      _turns = every == null ? null : Timer.periodic(Duration(seconds: every), (_) => step(1));
    }
    final flows = smooth && !menu;
    if (flows == _flow.isActive) return;
    _flowedTo = null;
    flows ? _flow.start() : _flow.stop();
  }

  void _flowed(Duration at) {
    // No more than a few frames' worth: with Hon out of sight none came.
    final by = math.min((at - (_flowedTo ?? at)).inMicroseconds, 100000) / Duration.microsecondsPerSecond;
    _flowedTo = at;
    final life = WidgetsBinding.instance.lifecycleState;
    final inFront = life == null || life == AppLifecycleState.resumed || life == AppLifecycleState.inactive && isDesktop(context);
    if (inFront && fingers.isEmpty && (_route?.isCurrent ?? true)) stripFlow(by);
  }

  final _broken = <String>{};

  @override
  bool _pageThere(ReadChapter c, int i) => c.session.heights.containsKey(i) || _broken.contains(ImageCacheDisk.pageKey(c.gallery, i));

  void _failedAt(ReadChapter c, int i) {
    if (!mounted) return;
    _broken.add(ImageCacheDisk.pageKey(c.gallery, i));
    reading.arrived(c, i);
  }

  /// Whether pages show in pairs, which can be moved by one.
  @override
  bool get paired => !webtoon && _two(Size(viewW, viewH));

  @override
  void _shiftPages() {
    if (webtoon) return;
    if (!paired) {
      return toast(context, tr('Only pages side by side can be shifted'),
          action: (tr('Two pages'), () => app.settings.pickPages(widget.gallery, 'always')));
    }
    if (chapter.session.shift(joinStrips: app.settings.b('reader.joinStrips'))) return setState(() {});
    app.settings.pickCoverAlone(widget.gallery, !app.settings.coverAloneFor(widget.gallery));
  }

  @override
  void _setMode(String m) {
    final keep = page, within = reading.within;
    app.settings.pickMode(widget.gallery, m, tall: chapter.session.tall);
    forgetPager();
    setState(() => zoomed = sharp = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      reading.turnTo(keep, within: within);
      webtoon ? stripToReading() : pagerToReading();
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    // The panel's own controls take the keys while one of them is picked.
    if (panelOpen && e.logicalKey == LogicalKeyboardKey.escape) {
      if (e is KeyDownEvent) _closePanels();
      return KeyEventResult.handled;
    }
    if (settingsFocus.hasFocus) return KeyEventResult.ignored;
    final vol = app.settings.s('reader.volumeKeys');
    final up = e.logicalKey == LogicalKeyboardKey.audioVolumeUp, down = e.logicalKey == LogicalKeyboardKey.audioVolumeDown;
    if (vol != 'off' && (up || down)) {
      if (e is! KeyUpEvent) _turn((vol == 'up') == up ? 1 : -1, held: e is KeyRepeatEvent);
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (isModifier(e.logicalKey)) return KeyEventResult.ignored;
    final name = chordOf(e);
    for (final a in readerActions.keys) {
      if (app.settings.keysFor(a).contains(name)) {
        // In right-to-left mode the arrow keys follow the page flow.
        var run = a;
        if (mode == 'rtl') {
          const back = {'next': 'prev', 'skipNext': 'skipPrev', 'nextChapter': 'prevChapter'};
          if (name.endsWith('Arrow Right')) run = back[a] ?? a;
          if (name.endsWith('Arrow Left')) run = {for (final e in back.entries) e.value: e.key}[a] ?? a;
        }
        final held = e is KeyRepeatEvent;
        if (run == 'next' || run == 'prev') {
          _turn(run == 'next' ? 1 : -1, held: held);
        } else if (!held || run == 'zoomIn' || run == 'zoomOut') {
          act(run);
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  String _actionAt(Offset p) {
    final s = app.settings, f = p.dx / viewW, z = s.d('reader.tapZone') / 100;
    final left = s.s('reader.tapLeft'), right = s.s('reader.tapRight');
    // Sides already swapped by hand are right for this direction as they are.
    final turned = mode == 'rtl' && s.b('reader.tapFlow') && left == 'prev' && right == 'next';
    return f < z ? (turned ? right : left) : f > 1 - z ? (turned ? left : right) : s.s('reader.tapCenter');
  }

  Timer? _tapWait;
  bool _tapOpen = false; // a second tap would make the last one a double-tap
  VoidCallback? _tapRest; // what the last tap does, once it isn't one
  bool? _menuWas; // before the last tap
  Offset _tapAt = Offset.zero;

  /// By touch, a tap where a double-tap zooms holds until no finger lands again. A slower second
  /// tap still zooms, and puts the bars back as they were. A mouse's clicks act at once.
  @override
  void _tap(TapUpDetails d, {VoidCallback? zoom}) {
    if (panelOpen) {
      _closePanels();
      return _setMenu(false);
    }
    final touch = !isDesktop(context), at = _onScreen(d.globalPosition);
    // A page zoomed by touch is being panned, not turned.
    final a = zoomed && touch ? 'menu' : _actionAt(at);
    final doubles = zoom != null && app.settings.d('reader.doubleTapZoom') > 1 && (a == 'menu' || (touch && !app.settings.b('reader.fastTaps')));
    if (doubles && _tapOpen && _nearTap(at)) {
      if (_tapRest == null) _setMenu(_menuWas ?? menu);
      _tapRest = null;
      _finishTap();
      return zoom();
    }
    _finishTap();
    if (!doubles) return act(a);
    _tapAt = at;
    _menuWas = menu;
    setState(() => _tapOpen = true);
    if (!touch) {
      act(a);
      _tapWait = Timer(kDoubleTapTimeout, _finishTap);
      return;
    }
    _tapRest = () => act(a);
    _tapWait = Timer(tapHold, () {
      // Only the bars can be taken back.
      if (a != 'menu') return _finishTap();
      _tapRest = null;
      act(a);
      _tapWait = Timer(kDoubleTapTimeout - tapHold, _finishTap);
    });
  }

  bool _nearTap(Offset at) => (at - _tapAt).distance < kDoubleTapSlop;

  /// The last tap was just that: it acts, if it hasn't yet.
  void _finishTap() {
    _tapWait?.cancel();
    if (!_tapOpen || !mounted) return;
    final rest = _tapRest;
    _tapRest = null;
    setState(() => _tapOpen = false);
    rest?.call();
  }

  @override
  void _zoomedTo(bool on, {bool moving = false}) {
    final clear = moving ? sharp : on;
    if (zoomed == on && sharp == clear) return;
    setState(() {
      zoomed = on;
      sharp = clear;
    });
  }

  final _view = GlobalKey();
  final _keys = FocusNode();

  @override
  void _showSettings(bool on) {
    if (!on) return _closePanels();
    setState(() {
      settingsOpen = true;
      listOpen = lookOpen = false;
    });
  }

  @override
  void _showLook(bool on) {
    if (!on) return _closePanels();
    setState(() {
      lookOpen = true;
      listOpen = settingsOpen = false;
    });
  }

  @override
  void _toggleList() {
    final open = _listKept || _listOver;
    if (_listKept) app.settings.set('reader.chaptersOpen', false);
    if (open) return _closePanels();
    setState(() {
      listOpen = true;
      settingsOpen = lookOpen = false;
    });
  }

  @override
  void _keepList() {
    listOpen = _listKept;
    app.settings.set('reader.chaptersOpen', !_listKept);
  }

  @override
  void _closePanels() {
    if (listOpen && _wanted is ChapterEntry) _wanted = null;
    setState(() => settingsOpen = listOpen = lookOpen = false);
    _keys.requestFocus();
  }

  /// Where on the reader a tap was: tap zones are the screen's, not a page's, which may be halfway
  /// in while it slides.
  Offset _onScreen(Offset global) => (_view.currentContext?.findRenderObject() as RenderBox?)?.globalToLocal(global) ?? global;

  void _fingerDown(PointerDownEvent e) {
    if (settingsFocus.hasFocus) _keys.requestFocus();
    settleStripZoom();
    pageZoom.page?.settle();
    if (e.kind != PointerDeviceKind.touch) return;
    // Perhaps a double-tap's second: what it turns out to be decides.
    if (_tapOpen && _nearTap(e.localPosition)) _tapWait?.cancel();
    fingers[e.pointer] = e.localPosition;
    stripFingerStart();
    // Two fingers never scroll or turn pages.
    if (fingers.length == 2) setState(() {});
  }

  void _fingerUp(PointerEvent e) {
    // Not a tap, or it would be over: a scroll or a pinch came after the last one.
    if (_tapOpen && !(_tapWait?.isActive ?? false)) _tapWait = Timer(Duration.zero, _finishTap);
    if (fingers.remove(e.pointer) == null || fingers.length != 1) return;
    stripFingerStart();
    if (webtoon && (wz - 1).abs() < .06) stripZoomTo(1, Offset(viewW / 2, viewH / 2));
    setState(() {});
  }

  void _fingerMove(PointerMoveEvent e) {
    if (!fingers.containsKey(e.pointer)) return;
    if (webtoon) return stripFingerMove(e);
    fingers[e.pointer] = e.localPosition;
  }

  @override
  void forgetPage(AppImage page) {
    _ahead.removeWhere((provider, held) {
      if (provider is! BoxImage || provider.image != page) return false;
      held.$1.removeListener(held.$2);
      return true;
    });
    BoxImage.forget(page);
    _broken.remove(page.key);
    pageCuts.remove(page);
    _forgetCut(page.key);
    setState(() => retryTick[page.key] = (retryTick[page.key] ?? 0) + 1);
  }

  @override
  Widget _img(ReadChapter c, int i, BoxFit fit, {bool full = false, Alignment alignment = Alignment.center}) {
    final key = ImageCacheDisk.pageKey(c.gallery, i);
    // One already shown whole stays so until its borders are found.
    final waits = !_cutKnown(c, i) && !c.session.heights.containsKey(i);
    return MetaData(metaData: _PageMark(c, i), child: ReaderPageImage(
      key: ValueKey('$key-${retryTick[key] ?? 0}'),
      provider: waits ? smallPage(image(c, i), trimWidth) : _decoded(c, i, full: full),
      fit: fit,
      alignment: alignment,
      cut: c.session.cutOf(i),
      colors: readerColors(app.settings, tone: app.settings.toneFor(widget.gallery)),
      ready: !waits && !webtoon && this.fit == 'contain' || c.session.heights.containsKey(i),
      label: '${i + 1}',
      source: app.sources[c.gallery.source],
      onSize: (info) => _measured(c, i, _fileSize(c, i, info)),
      onFailed: () => _failedAt(c, i),
      onRetry: () => setState(() {
        _uncut.remove(key);
        BoxImage.forget(image(c, i));
        retryTick[key] = (retryTick[key] ?? 0) + 1;
      }),
      whyUnread: c.pages == null ? null : (e) => app.library.whyUnread(c.gallery.seriesKey, e),
      elsewhere: c.pages == null ? elsewhere(c.gallery, app.sources) : const [],
      onElsewhere: (s) => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => ReaderScreen(galleryOn(c.gallery, s), start: i, chapters: widget.chapters, ending: widget.ending))),
    ));
  }

  bool _trimmed = false;

  Widget _content() {
    final s = app.settings;
    final trim = !webtoon && s.trimFor(widget.gallery);
    for (final c in reading.chapters) {
      c.session
        ..trim = trim
        ..rtl = mode == 'rtl';
    }
    if (trim != _trimmed) {
      _trimmed = trim;
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _preload() : null);
    }
    if (mode != _lastMode) {
      // Also hit when the mode changes in the settings sheet.
      if (_lastMode != null) {
        forgetPager();
        resetStripZoom();
        zoomed = sharp = false;
      }
      if (webtoon) wz = chapter.session.keptZoom ?? 1;
      _lastMode = mode;
      if (auto) scheduleMicrotask(_runAuto);
    }
    if (webtoon) {
      reading.arrange(paged: false);
      return stripView();
    }
    return pagerView(two: _two(Size(viewW, viewH)), coverAlone: s.coverAloneFor(widget.gallery), joinStrips: s.b('reader.joinStrips'));
  }

  String? _lastMode;
  double _lastW = 0, _lastWindow = 0;

  @override
  Widget build(BuildContext context) {
    if (count == 0 && !reading.chained) {
      return Scaffold(appBar: AppBar(), body: EmptyState(Icons.image_not_supported, tr('No pages')));
    }
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) {
        final window = MediaQuery.sizeOf(context).width;
        return Scaffold(
        backgroundColor: readerShade(app.settings, background),
        body: Focus(
          autofocus: true,
          focusNode: _keys,
          onKeyEvent: _key,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_listKept) ReaderChapters(chapter.gallery, onRead: _readChapter, onKeep: _keepList, bar: _barStart(context)),
            Expanded(key: _view, child: LayoutBuilder(builder: (context, box) {
            viewW = box.maxWidth;
            viewH = box.maxHeight;
            if (!isDesktop(context)) unawaited(_askBarRoom(box.biggest));
            final turned = webtoon && _lastW > 0 && _lastW != viewW;
            if (turned && window == _lastWindow) stripRoom(_lastW);
            _lastW = viewW;
            _lastWindow = window;
            if (webtoon && (reading.at > 0 || reading.within != null) && (!scroll.hasClients || turned)) {
              _placing = true;
              WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? stripToReading() : null);
            }
            final hides = isDesktop(context) && !bars && app.settings.b('reader.hidePointer');
            const over = TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 4), Shadow(blurRadius: 4)]);
            final footer = [
              if (app.settings.b('reader.pageNumber')) Text('${page + 1} / $count', style: over),
              if (app.settings.b('reader.clock')) const ReaderClock(style: over),
            ];
            return ValueListenableBuilder(
                valueListenable: _resting,
                builder: (_, resting, page) => MouseRegion(
                    cursor: hides && resting ? SystemMouseCursors.none : MouseCursor.defer, onHover: _hover, onExit: (_) => _mouseMoved(null), child: page),
                child: Listener(onPointerSignal: _wheel, child: Stack(children: [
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
                    onLongPressHint: tr('Page menu'),
                    onLongPress: _pageMenu,
                    child: pageHold(child: _content()),
                  ),
                ),
              ),
              if (footer.isNotEmpty && !bars && reading.gap == null)
                Positioned(
                  bottom: 6, left: 0, right: 0,
                  child: IgnorePointer(
                    child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: Gaps.wide, children: footer),
                  ),
                ),
              if (isDesktop(context)) ...[
                if (bars) Positioned.fill(child: accented((context) => Stack(fit: StackFit.expand, children: desktopBars(context)))),
              ] else
                Positioned.fill(
                  // The second tap of a double-tap is the page's, not a button's that just came up.
                  child: IgnorePointer(
                    ignoring: _tapOpen,
                    child: AnimatedSwitcher(
                      // Glass can't fade: its blur only shows at full strength.
                      // In about as slowly as Android's own bars, so both come up together.
                      duration: iosStyle(context) ? Duration.zero : Motion.of(Motion.slow),
                      reverseDuration: iosStyle(context) ? Duration.zero : Motion.of(Motion.fast),
                      child: bars
                          ? MediaQuery(
                              key: const ValueKey('bars'),
                              data: _withBarRoom(MediaQuery.of(context)),
                              child: accented((context) => Stack(fit: StackFit.expand, children: touchBars(context))),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
            ])));
          })),
          ]),
        ),
      );
      },
    );
  }
}
