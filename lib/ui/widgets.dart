import 'dart:async';
import 'dart:io';
import 'dart:math' show max, sqrt;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:avif/avif.dart' show avifBuilt;
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/change.dart';
import '../core/cover_colors.dart' show CoverPixels;
import '../core/images.dart';
import '../core/local_pages.dart';
import '../core/plain_picture.dart';
import '../core/work.dart' show Pool, Retry, SharedStop, Stop, Stopped;
import '../core/l10n.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'tokens.dart';

/// "about 12 min left".
String timeLeft(Duration d) => d.inMinutes >= 90 ? tr('about {n} h left', {'n': (d.inMinutes / 60).round()}) : tr('about {n} min left', {'n': max(1, (d.inSeconds / 60).ceil())});

/// For pages that keep taking in answers while another covers them (the reader over a search):
/// [whenShown] changes the state at once, but rebuilds only while the page shows, and once when
/// it shows again.
mixin RebuildWhenShown<T extends StatefulWidget> on State<T> {
  ValueListenable<TickerModeData>? _shown;
  bool _missed = false;

  bool get _showing => _shown?.value.enabled ?? true;

  void whenShown(VoidCallback change) {
    change();
    if (_showing) {
      setState(() {});
    } else {
      _missed = true;
    }
  }

  /// Called when the page shows or is covered, and at first.
  void onShown(bool shown) {}

  void _caughtUp() {
    onShown(_showing);
    if (!_showing || !_missed) return;
    _missed = false;
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown?.removeListener(_caughtUp);
    _shown = TickerMode.getValuesNotifier(context)..addListener(_caughtUp);
    onShown(_showing);
  }

  @override
  void dispose() {
    _shown?.removeListener(_caughtUp);
    super.dispose();
  }
}

/// Rebuilds when one of [on] changes (parts of stores, or any other listenable), and while it
/// isn't shown (under the reader) waits until it is. In debug builds it checks that [builder]
/// reads nothing from a store that [on] doesn't cover.
class Watch extends StatefulWidget {
  const Watch({super.key, required this.on, required this.builder, this.child});
  final List<Listenable> on;
  final Widget Function(BuildContext context, Widget? child) builder;
  final Widget? child;

  @override
  State<Watch> createState() => _WatchState();
}

class _WatchState extends State<Watch> with RebuildWhenShown {
  late Listenable _on;

  void _changed() => whenShown(() {});

  @override
  void initState() {
    super.initState();
    _on = Listenable.merge(widget.on)..addListener(_changed);
  }

  @override
  void didUpdateWidget(Watch old) {
    super.didUpdateWidget(old);
    if (listEquals(old.on, widget.on)) return;
    _on.removeListener(_changed);
    _on = Listenable.merge(widget.on)..addListener(_changed);
  }

  @override
  void dispose() {
    _on.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!kDebugMode) return widget.builder(context, widget.child);
    final (w, seen) = Reads.of(() => widget.builder(context, widget.child));
    final left = Reads.missing(seen, widget.on);
    assert(left.isEmpty, 'Watch reads $left but listens only to ${widget.on}');
    return w;
  }
}

/// What a site's request limit holds back, once it's long enough to notice; nothing otherwise.
class WaitLine extends StatefulWidget {
  final Source? source;
  final TextStyle? style;
  final TextAlign textAlign;
  final int maxLines;

  /// Shown while nothing waits.
  final Widget or;
  const WaitLine(this.source, {super.key, this.style, this.textAlign = TextAlign.center, this.maxLines = 2, this.or = const SizedBox.shrink()});

  @override
  State<WaitLine> createState() => _WaitLineState();
}

class _WaitLineState extends State<WaitLine> {
  late final Timer _tick;
  String _text = '';

  String _now() {
    final s = widget.source, wait = s?.waiting.inSeconds ?? 0;
    return s == null || wait < 2 ? '' : tr("Waiting for {site}'s request limit, about {s} s.", {'site': s.name, 's': wait});
  }

  @override
  void initState() {
    super.initState();
    _text = _now();
    // Rebuilt only when the text changes, so nothing is drawn again while no limit holds.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final t = _now();
      if (t != _text) setState(() => _text = t);
    });
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _text.isEmpty
      ? widget.or
      : Text(_text, textAlign: widget.textAlign, maxLines: widget.maxLines, overflow: TextOverflow.ellipsis, style: widget.style);
}

String timeAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return tr('just now');
  if (d.inHours < 1) return tr('{n} min ago', {'n': d.inMinutes});
  if (d.inDays < 1) return tr('{n} h ago', {'n': d.inHours});
  if (d.inDays == 1) return tr('yesterday');
  if (d.inDays < 14) return tr('{n} days ago', {'n': d.inDays});
  if (d.inDays < 61) return tr('{n} weeks ago', {'n': d.inDays ~/ 7});
  final months = d.inDays * 12 ~/ 365;
  return months < 24 ? tr('{n} months ago', {'n': months}) : tr('{n} years ago', {'n': d.inDays ~/ 365});
}

/// Fetched through the app's own client (proxy, cookies, disk cache).
class AppImage extends ImageProvider<AppImage> {
  final String key;
  final Future<Uri> Function(int attempt) url;
  final Future<Uint8List> Function(Uri, Uint8List)? fix;

  /// Stops once whoever asked doesn't need it any more: its download ends where it is.
  final Stop? stop;

  /// Where the picture comes from now, to tell whether the cached file is still it.
  final Future<Uri?> Function()? check;

  /// The source it's for, whose rate limits it keeps.
  final String? source;

  /// The code that fetches it ([Source.codeId]), for a page: what other code fetched isn't it.
  final String? by;

  /// A cover: fetched and decoded a few at a time, newest first, and dropped, or its download
  /// ended, once nothing shows it. Only its first frame is drawn.
  final bool cover;
  const AppImage(this.key, this.url, {this.fix, this.stop, this.check, this.source, this.by, this.cover = false});

  factory AppImage.url(String u, {String? source}) => AppImage(u, (_) async => Uri.parse(u), source: source, cover: true);

  @override
  Future<AppImage> obtainKey(ImageConfiguration c) => SynchronousFuture(this);

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream, AppImage key, ImageErrorListener handleError) {
    joinLoad(key);
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }

  @override
  ImageStreamCompleter loadImage(AppImage key, ImageDecoderCallback decode) => loadAs(this, decode);

  /// The picture's file as the site sent it, kept already or fetched.
  Future<Uint8List> bytes() => app.images.get(key, url, fix: fix, stop: stop, check: check, source: source, by: by);

  /// Pages on their way, by the image cache's key.
  static final _loads = <Object, SharedStop>{};

  /// Before the image cache is asked for [cacheKey]: it hands out a load already on its way, so
  /// this one's [stop] joins it. One everybody left, which ends only when the site answers, is
  /// taken out, for the page to be asked for anew.
  void joinLoad(Object cacheKey) {
    final going = _loads[cacheKey];
    if (going == null) return;
    if (!going.stop.stopped) return going.join(stop);
    _loads.remove(cacheKey);
    PaintingBinding.instance.imageCache.evict(cacheKey);
  }

  /// Loads it for the image cache's [cacheKey], which a failure takes out so it's asked for
  /// again next time ([BoxImage] keeps it under a key of its own).
  ImageStreamCompleter loadAs(Object cacheKey, ImageDecoderCallback decode) {
    if (!cover) return MultiFrameImageStreamCompleter(codec: _load(cacheKey, decode), scale: 1);
    final done = Completer<ImageInfo>();
    final c = _CoverCompleter(done.future);
    done.complete(_cover(cacheKey, decode, c.unseen));
    return c;
  }

  Future<ImageInfo> _cover(Object cacheKey, ImageDecoderCallback decode, Stop unseen) async {
    try {
      // A try that failed gives its place back while it waits to try again.
      return await ImageCacheDisk.retries.run(
          (attempt) => app.covers.run(() async {
                final bytes = await app.images.get(key, url, fix: fix, stop: unseen, check: check, source: source, tries: const Retry(1), attempt: attempt);
                final codec = await unseen.step(decode(await imageBuffer(bytes)));
                try {
                  return ImageInfo(image: (await codec.getNextFrame()).image);
                } finally {
                  codec.dispose();
                }
              }, stop: unseen),
          stop: unseen);
    } on Stopped {
      // Nothing shows it to tell: it's forgotten, and asked for anew when shown again.
      _forget(cacheKey);
      return Completer<ImageInfo>().future;
    } catch (_) {
      _forget(cacheKey);
      rethrow;
    }
  }

  Future<ui.Codec> _load(Object cacheKey, ImageDecoderCallback decode) async {
    final going = _loads[cacheKey] = SharedStop()..join(stop);
    try {
      return await decode(await imageBuffer(await app.images.get(key, url, fix: fix, stop: going.stop, check: check, source: source, by: by)));
    } catch (_) {
      // Only while it's still this load the cache has there.
      if (_loads[cacheKey] == going) _forget(cacheKey);
      rethrow;
    } finally {
      if (_loads[cacheKey] == going) _loads.remove(cacheKey);
    }
  }

  /// Not kept, so it's asked for again when shown again (or on Retry after a failure).
  static void _forget(Object cacheKey) => Future.microtask(() => PaintingBinding.instance.imageCache.evict(cacheKey));

  @override
  bool operator ==(Object other) => other is AppImage && other.key == key && other.by == by;
  @override
  int get hashCode => Object.hash(key, by);
}

/// A cover that is asked for only while its page is on screen. Flutter's [Image] keeps waiting
/// for a picture it hasn't drawn yet even on a hidden page (another section, a tab behind,
/// a page under the reader), which would keep that cover wanted and fetched ahead of the ones in
/// sight. Until its first picture, a hidden one is left out; once drawn, it stays.
class CoverImage extends StatefulWidget {
  const CoverImage(this.image,
      {super.key, this.fit, this.filterQuality = FilterQuality.medium, this.gaplessPlayback = false, this.frameBuilder, this.errorBuilder, this.colorKey});
  final ImageProvider image;

  /// The cover's name in [CoverColors]: once drawn, its colour is worked out for its title's page.
  final String? colorKey;
  final BoxFit? fit;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

/// Whether covers that come in while their page scrolls are decoded light ([BoxImage.light]), and
/// again in full once it rests, those in sight. Android's graphics memory is the phone's own, and
/// off screen nobody sees the difference.
@visibleForTesting
var lightCovers = Platform.isAndroid;

/// Light covers whose page came to rest, sharpened a few at a time once it has for a moment.
final _toSharpen = <_CoverImageState>{};
final _sharpening = Pool(2);
Timer? _sharpenSoon;

class _CoverImageState extends State<CoverImage> {
  ImageProvider? _drawn, _told;
  String? _colored;
  void Function()? _giveUp;

  /// What's shown: the cover, or its light version.
  late ImageProvider _image;
  var _chosen = false, _shown = false;
  var _pages = const <ScrollPosition>[];
  void Function()? _leave;

  bool get _moving => _pages.any((p) => p.isScrollingNotifier.value);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _unwatch();
    _pages = [for (var s = Scrollable.maybeOf(context); s != null; s = Scrollable.maybeOf(s.context)) s.position];
    if (lightCovers) {
      for (final p in _pages) {
        p.isScrollingNotifier.addListener(_scrolled);
      }
    }
    if (!_chosen) _choose();
  }

  @override
  void didUpdateWidget(CoverImage old) {
    super.didUpdateWidget(old);
    if (old.image == widget.image) return;
    _choose();
    if ((widget.colorKey, _colored) case (final key?, final shown?) when widget.gaplessPlayback) app.coverColors.inPlaceOf(key, shown);
  }

  void _unwatch() {
    for (final p in _pages) {
      p.isScrollingNotifier.removeListener(_scrolled);
    }
  }

  void _choose() {
    _chosen = true;
    _leave?.call();
    final cover = widget.image;
    _image = lightCovers && cover is BoxImage && _moving ? cover.asLight() : cover;
  }

  void _scrolled() {
    if (_moving) {
      _leave?.call();
      _wait(false);
    } else if (_image != widget.image) {
      _wait(true);
    }
  }

  void _wait(bool on) {
    if (on ? !_toSharpen.add(this) : !_toSharpen.remove(this)) return;
    _sharpenSoon?.cancel();
    if (_toSharpen.isEmpty) return;
    _sharpenSoon = Timer(const Duration(milliseconds: 200), () {
      final all = [..._toSharpen];
      _toSharpen.clear();
      for (final c in all) {
        unawaited(_sharpening.run(c._sharpen));
      }
    });
  }

  bool get _inSight {
    final box = context.findRenderObject();
    if (!_shown || box is! RenderBox || !box.hasSize) return false;
    return (box.localToGlobal(Offset.zero) & box.size).overlaps(Offset.zero & MediaQuery.sizeOf(context));
  }

  /// Decodes the cover in full and shows it in the light one's place. It's kept only while it's on
  /// screen: the light one is what the image cache holds.
  Future<void> _sharpen() async {
    final full = widget.image, light = _image;
    if (!mounted || _moving || light == full || light is! BoxImage || !light.isSmaller || !_inSight) return;
    final done = Completer<void>(), stream = full.resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    void leave() {
      if (done.isCompleted) return;
      _leave = null;
      done.complete();
      stream.removeListener(listener);
    }

    listener = ImageStreamListener((info, _) {
      info.dispose();
      if (done.isCompleted) return;
      setState(() => _image = full);
      _leave = null;
      done.complete();
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        stream.removeListener(listener);
        PaintingBinding.instance.imageCache.evict(await full.obtainKey(ImageConfiguration.empty), includeLive: false);
      });
    }, onError: (_, _) => leave());
    _leave = leave;
    stream.addListener(listener);
    await done.future;
  }

  void _settled() {
    if (_told == widget.image) return;
    _told = widget.image;
    CoverSettled.tell(this);
  }

  void _color() {
    final key = widget.colorKey;
    if (key == null || key.isEmpty || key == _colored || !app.settings.b('detail.coverColors')) return;
    _giveUp?.call();
    _colored = key;
    final image = _image;
    _giveUp = app.coverColors.soon(key, () => coverPixels(image), moving: () => mounted && _moving);
  }

  @override
  void dispose() {
    _giveUp?.call();
    _leave?.call();
    _unwatch();
    _wait(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = TickerMode.valuesOf(context).enabled, back = shown && !_shown;
    _shown = shown;
    if (back && !_moving && _image != widget.image) _wait(true);
    if (!shown && _drawn != widget.image) {
      const empty = SizedBox.expand();
      return widget.frameBuilder?.call(context, empty, null, false) ?? empty;
    }
    final cover = widget.image, image = _image;
    return Image(
      image: image,
      fit: widget.fit,
      filterQuality: widget.filterQuality,
      gaplessPlayback: widget.gaplessPlayback,
      errorBuilder: widget.errorBuilder,
      frameBuilder: (context, child, frame, sync) {
        if (frame != null || sync) {
          _drawn = cover;
          _color();
          _settled();
        } else if (image is BoxImage) {
          final other = image.decodedElsewhere();
          if (other != null) {
            _settled();
            return Image(image: other, fit: widget.fit, filterQuality: widget.filterQuality);
          }
        }
        return widget.frameBuilder?.call(context, child, frame, sync) ?? child;
      },
    );
  }
}

/// A cover has something to show: its picture, or that there is none.
class CoverSettled extends Notification {
  const CoverSettled();

  /// After this frame, since covers find out while building.
  static void tell(State cover) =>
      WidgetsBinding.instance.addPostFrameCallback((_) => cover.mounted ? const CoverSettled().dispatch(cover.context) : null);
}

/// In place of a cover that isn't there or can't be read.
class NoCover extends StatefulWidget {
  const NoCover({super.key});
  @override
  State<NoCover> createState() => _NoCoverState();
}

class _NoCoverState extends State<NoCover> {
  @override
  void initState() {
    super.initState();
    CoverSettled.tell(this);
  }

  @override
  Widget build(BuildContext context) => Center(child: Icon(Icons.image_outlined, color: Palette(context).s.outline));
}

/// [image]'s pixels, for its colour: from a decoded copy of it at any
/// size, else decoded for this. Null when it can't be had. Read from the decoded picture itself:
/// one drawn first came back with an earlier picture's pixels on some phones' Vulkan. Covers
/// shown there are drawn ones ([plainCovers]), so it's decoded again.
Future<CoverPixels?> coverPixels(ImageProvider image) async {
  BoxImage small({bool read = false}) => BoxImage(image is BoxImage ? image.image : image, width: 128, height: 128, fit: BoxFit.contain, read: read);
  final from = plainCovers ? small(read: true) : image is BoxImage ? image : small();
  final stream = ((plainCovers ? null : from.decodedElsewhere()) ?? from).resolve(ImageConfiguration.empty);
  final done = Completer<ui.Image?>();
  final listener = ImageStreamListener((info, _) {
    if (!done.isCompleted) done.complete(info.image.clone());
    info.dispose();
  }, onError: (_, _) {
    if (!done.isCompleted) done.complete(null);
  });
  stream.addListener(listener);
  final img = await done.future;
  stream.removeListener(listener);
  if (img == null) return null;
  try {
    final all = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    return all == null ? null : (rgba: all, width: img.width, height: img.height);
  } finally {
    img.dispose();
  }
}

/// A cover's completer, which knows whether anything still shows it. The image cache listens to
/// every image until it has loaded, so a cover left with only that one listener is on no screen:
/// [unseen] stops then. A widget handing the cover to another in one frame removes its listener
/// after the other added one, so the count is looked at once the frame's work is done.
class _CoverCompleter extends OneFrameImageStreamCompleter {
  _CoverCompleter(super.image);
  final unseen = Stop();
  var _listeners = 0;

  @override
  void addListener(ImageStreamListener listener) {
    _listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    _listeners--;
    super.removeListener(listener);
    if (_listeners <= 1) scheduleMicrotask(() => _listeners <= 1 ? unseen.stop() : null);
  }
}

/// Files' own sizes in pixels, seen by [BoxImage] before it decodes them smaller: the reader joins
/// strips and draws "Original size" by them. The oldest go past a few thousand.
final fileSizes = <ImageProvider, Size>{};

/// Whether covers go through [withoutSmaller].
@visibleForTesting
var plainCovers = Platform.isAndroid;

/// Decodes at the size [fit] draws it in a [width]×[height] box (physical pixels), never larger
/// than the file. Sizing by width alone left wide covers a few pixels tall, then blown up.
class BoxImage extends ImageProvider<BoxImageKey> {
  final ImageProvider image;
  final int width, height;
  final BoxFit fit;

  /// A page the reader shows, kept apart from covers in the image cache.
  final bool page;

  /// One too tall for the graphics chip comes as a [PiecedImage], for [PagePicture] to draw.
  final bool pieces;

  /// Decoded with no more pixels than [_lightest], if that's fewer.
  final bool light;

  /// For its pixels to be read, so never one [withoutSmaller] drew.
  final bool read;
  const BoxImage(this.image, {required this.width, required this.height, required this.fit, this.page = false, this.pieces = false, this.light = false, this.read = false});

  /// Less than half the pixels a phone draws a cover with: fine while it moves, but the thin lines of
  /// black-and-white ones break up.
  static const _lightest = 256 * 384;

  BoxImage asLight() => BoxImage(image, width: width, height: height, fit: fit, page: page, pieces: pieces, light: true);

  /// Whether the light one has fewer pixels, as far as its file's size is known.
  bool get isSmaller {
    final file = fileSizes[image];
    if (!light || file == null) return light;
    final w = file.width.toInt(), h = file.height.toInt();
    return _size(w, h, light: true).width != _size(w, h, light: false).width;
  }

  ui.TargetImageSize _size(int w, int h, {required bool light}) {
    final sx = width / w, sy = height / h;
    final s = fit == BoxFit.cover ? (sx > sy ? sx : sy) : (sx < sy ? sx : sy), most = light ? sqrt(_lightest / (w * h)) : 1;
    if (light && most < 1 && most < s) return ui.TargetImageSize(width: (w * most).floor().clamp(1, w), height: (h * most).floor().clamp(1, h));
    if (s >= 1) return const ui.TargetImageSize();
    return ui.TargetImageSize(width: (w * s).ceil().clamp(1, w), height: (h * s).ceil().clamp(1, h));
  }

  /// Rounded up so resizing a window or grid doesn't decode again for every pixel.
  factory BoxImage.of(BuildContext c, ImageProvider image, Size box, BoxFit fit) {
    final dpr = MediaQuery.devicePixelRatioOf(c);
    int up(double v) => ((v * dpr / 64).ceil() * 64).clamp(64, 8192);
    return BoxImage(image, width: up(box.width), height: up(box.height), fit: fit);
  }

  @override
  bool operator ==(Object other) =>
      other is BoxImage && other.image == image && other.width == width && other.height == height && other.fit == fit && other.page == page && other.pieces == pieces && other.light == light && other.read == read;
  @override
  int get hashCode => Object.hash(image, width, height, fit, page, pieces, light, read);

  @override
  Future<BoxImageKey> obtainKey(ImageConfiguration c) {
    final inner = image.obtainKey(c);
    if (inner is SynchronousFuture<Object>) {
      late Object k;
      inner.then((v) => k = v);
      return SynchronousFuture(BoxImageKey(k, width, height, fit, page: page, pieces: pieces, light: light, read: read));
    }
    return inner.then((k) => BoxImageKey(k, width, height, fit, page: page, pieces: pieces, light: light, read: read));
  }

  @override
  void resolveStreamForKey(ImageConfiguration configuration, ImageStream stream, BoxImageKey key, ImageErrorListener handleError) {
    if (image case final AppImage a) a.joinLoad(key);
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }

  /// The sizes each picture was last asked for at, newest last, to find one already decoded.
  static final _sizes = <ImageProvider, List<BoxImage>>{};

  /// The same picture at another size, already decoded, to draw until this one is: going from a
  /// list's cover to its page's bigger one, or after a window was resized.
  BoxImage? decodedElsewhere() {
    final cache = PaintingBinding.instance.imageCache;
    BoxImage? best;
    for (final b in _sizes[image] ?? const <BoxImage>[]) {
      if (b == this || b.page != page) continue;
      final k = b.obtainKey(ImageConfiguration.empty);
      if (k is! SynchronousFuture<BoxImageKey>) continue;
      late BoxImageKey key;
      k.then((v) => key = v);
      final st = cache.statusForKey(key);
      if (!st.keepAlive && !(st.live && !st.pending)) continue;
      if (best == null || b.width * b.height > best.width * best.height) best = b;
    }
    return best;
  }

  /// Every size of [image] out of the image cache, so the next one shown loads it anew.
  static void forget(ImageProvider image) {
    for (final b in _sizes.remove(image) ?? const <BoxImage>[]) {
      unawaited(b.evict());
    }
  }

  void _asked() {
    final l = _sizes.remove(image) ?? [];
    l
      ..remove(this)
      ..add(this);
    if (l.length > 4) l.removeAt(0);
    _sizes[image] = l;
    if (_sizes.length > 4000) _sizes.remove(_sizes.keys.first);
  }

  @override
  ImageStreamCompleter loadImage(BoxImageKey key, ImageDecoderCallback decode) {
    _asked();
    ui.TargetImageSize size(int w, int h) {
      fileSizes[image] = Size(w.toDouble(), h.toDouble());
      if (fileSizes.length > 4000) fileSizes.remove(fileSizes.keys.first);
      return _size(w, h, light: light);
    }

    Future<ui.Codec> sized(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) async {
      final inPieces = pieces ? await decodeInPieces(buffer, size) : null;
      if (inPieces != null) return inPieces;
      final codec = (page ? null : await decodeShrunk(buffer, size)) ?? await decode(buffer, getTargetSize: page ? size : await inShape(buffer, size));
      return plainCovers && !page && !read ? withoutSmaller(codec) : codec;
    }

    if (image case final AppImage a) return a.loadAs(key, sized);
    // Flutter reads the file where its bytes aren't seen.
    if (image case FileImage(:final file)) {
      return MultiFrameImageStreamCompleter(codec: file.readAsBytes().then(imageBuffer).then(sized), scale: 1, debugLabel: file.path);
    }
    // ignore: invalid_use_of_protected_member
    return image.loadImage(key.inner, sized);
  }
}

ImageProvider pageImage(LocalPage page) => switch (page) {
      FilePage(:final file) => AvifFileImage.wanted(file) ? AvifFileImage(file.path) : FileImage(file),
      ZipPage() => ZipPageImage(page),
    };

/// Decoded straight from inside the archive.
class ZipPageImage extends ImageProvider<ZipPage> {
  final ZipPage page;
  const ZipPageImage(this.page);

  @override
  Future<ZipPage> obtainKey(ImageConfiguration c) => SynchronousFuture(page);

  @override
  bool operator ==(Object other) => other is ZipPageImage && other.page == page;
  @override
  int get hashCode => page.hashCode;

  @override
  ImageStreamCompleter loadImage(ZipPage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1, debugLabel: '$key');

  static Future<ui.Codec> _load(ZipPage key, ImageDecoderCallback decode) async {
    final bytes = await key.read();
    if (bytes.isEmpty) throw StateError('$key is empty');
    return decode(await imageBuffer(bytes));
  }
}

@immutable
class BoxImageKey implements ImageShelf {
  final Object inner;
  final int width, height;
  final BoxFit fit;
  @override
  final bool page;
  final bool pieces, light, read;
  const BoxImageKey(this.inner, this.width, this.height, this.fit, {this.page = false, this.pieces = false, this.light = false, this.read = false});
  @override
  bool operator ==(Object other) =>
      other is BoxImageKey && other.inner == inner && other.width == width && other.height == height && other.fit == fit && other.page == page && other.pieces == pieces && other.light == light && other.read == read;
  @override
  int get hashCode => Object.hash(inner, width, height, fit, page, pieces, light, read);
}

/// [undo] or [action] adds a button.
void toast(BuildContext c, String m, {VoidCallback? undo, (String, VoidCallback)? action}) {
  final a = undo != null ? (tr('Undo'), undo) : action;
  showToast(ScaffoldMessenger.of(c), m, Duration(seconds: a == null ? 3 : 6), action: a);
}

/// In place of the toast on screen and any waiting; [after] them instead.
void showToast(ScaffoldMessengerState to, String m, Duration shown, {(String, VoidCallback)? action, bool after = false}) {
  if (!after) to.clearSnackBars();
  to.showSnackBar(SnackBar(
    content: Text(m),
    duration: shown,
    persist: false,
    action: action == null ? null : SnackBarAction(label: action.$1, onPressed: action.$2),
  ));
}

/// Centered text, two capsule buttons side by side, or stacked when a label needs the width.
class IosAlert extends StatelessWidget {
  final String title, ok;
  final String? cancel;
  final Widget? content;
  final bool danger;
  final VoidCallback onOk;
  static const _side = 16.0;
  const IosAlert({super.key, required this.title, this.content, required this.ok, this.cancel, this.danger = false, required this.onOk});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final label = Theme.of(context).filledButtonTheme.style?.textStyle?.resolve(const {}) ?? text.labelLarge;
    Widget button(String words, Color? back, Color? front, VoidCallback press) => FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(46),
            padding: const EdgeInsets.symmetric(horizontal: _side),
            shape: const StadiumBorder(),
            backgroundColor: back,
            foregroundColor: front,
          ),
          onPressed: press,
          child: Text(words, maxLines: 1, overflow: TextOverflow.ellipsis),
        );
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            if (content != null) ...[
              const SizedBox(height: 6),
              DefaultTextStyle.merge(textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: p.muted), child: content!),
            ],
            SizedBox(height: 18),
            LayoutBuilder(builder: (context, box) {
              final no = button(cancel ?? tr('Cancel'), p.s.surfaceContainerHighest, p.s.onSurface, () => Navigator.pop(context));
              final yes = button(ok, danger ? StatusColors.iosRed(context) : null, danger ? Colors.white : null, onOk);
              final room = (box.maxWidth - 10) / 2 - 2 * _side;
              final fits = [ok, cancel ?? tr('Cancel')].every((l) => measureText(context, l, label).width <= room);
              return fits
                  ? Row(children: [Expanded(child: no), const SizedBox(width: 10), Expanded(child: yes)])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [yes, const SizedBox(height: 10), no]);
            }),
          ]),
        ),
      ),
    );
  }
}

/// [ok] names what happens ("Delete", not "OK"); [cancel] changes when it would sound like [ok].
Future<bool> confirm(BuildContext c, String title, String body, {required String ok, String? cancel, bool danger = false}) async =>
    await showDialog<bool>(
      animationStyle: Motion.popup,
      context: c,
      builder: (c) => iosStyle(c)
          ? IosAlert(title: title, content: Text(body), ok: ok, cancel: cancel, danger: danger, onOk: () => Navigator.pop(c, true))
          : AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(cancel ?? tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    ) ??
    false;

Future<String?> promptText(BuildContext c, String title,
    {String initial = '', String help = '', String hint = '', int lines = 1, bool obscure = false, bool number = false, String? ok}) {
  final save = ok ?? tr('Save');
  final t = TextEditingController(text: initial);
  Widget field(BuildContext c) => TextField(
        controller: t,
        autofocus: true,
        obscureText: obscure,
        minLines: lines,
        maxLines: obscure ? 1 : lines,
        keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : null,
        decoration: InputDecoration(hintText: hint.isEmpty ? null : hint, helperText: help.isEmpty ? null : help, helperMaxLines: 5),
        onSubmitted: lines == 1 ? (v) => Navigator.pop(c, v) : null,
      );
  return showDialog<String>(
    animationStyle: Motion.popup,
    context: c,
    builder: (c) => iosStyle(c)
        ? IosAlert(title: title, content: field(c), ok: save, onOk: () => Navigator.pop(c, t.text))
        : AlertDialog(
            title: Text(title),
            content: SizedBox(width: 480, child: field(c)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
              FilledButton(onPressed: () => Navigator.pop(c, t.text), child: Text(save)),
            ],
          ),
  );
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;

  /// Whether it fills a page of its own, which scrolls when large text on a small screen needs
  /// more room than there is. Not inside a list.
  final bool page;
  const EmptyState(this.icon, this.text, {super.key, this.action, this.page = false});
  @override
  Widget build(BuildContext context) {
    final body = Center(
      child: Padding(
        padding: EdgeInsets.fromLTRB(32, 32, 32, 32 + (page ? BarRoom.of(context) : 0)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
    if (!page) return body;
    return CustomScrollView(primary: false, slivers: [SliverFillRemaining(hasScrollBody: false, child: body)]);
  }
}

const _swatches = [
  0xFFE0436B, 0xFFE53935, 0xFFFB8C00, 0xFFFDD835, 0xFF43A047, 0xFF00897B, 0xFF00ACC1,
  0xFF1E88E5, 0xFF5E35B1, 0xFFD81B60, 0xFF795548, 0xFF607D8B, 0xFF000000, 0xFF202124, 0xFFFFFFFF
];

Future<int?> pickColor(BuildContext context, int initial) {
  var hsv = HSVColor.fromColor(Color(initial));
  final hex = TextEditingController();
  int value() => hsv.toColor().toARGB32() | 0xFF000000;
  void sync() => hex.text = (value() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  sync();
  return showDialog<int>(
    animationStyle: Motion.popup,
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      Widget slider(String l, double v, double max, HSVColor Function(double) f) => Row(children: [
            SizedBox(width: 76, child: Text(l)),
            Expanded(
                child: AppSlider(value: v, max: max, onChanged: (x) => set(() {
                      hsv = f(x);
                      sync();
                    }))),
          ]);
      return AlertDialog(
        title: Text(tr('Pick a color')),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(height: 48, decoration: BoxDecoration(color: hsv.toColor(), borderRadius: BorderRadius.circular(Radii.sm))),
              const SizedBox(height: 12),
              Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                for (final s in _swatches)
                  InkWell(
                    onTap: () => set(() {
                      hsv = HSVColor.fromColor(Color(s));
                      sync();
                    }),
                    child: Container(
                        width: 30, height: 30,
                        decoration: BoxDecoration(color: Color(s), shape: BoxShape.circle, border: Border.all(color: Theme.of(context).colorScheme.outline))),
                  ),
              ]),
              slider(tr('Hue'), hsv.hue, 360, (x) => hsv.withHue(x.clamp(0, 359.9))),
              slider(tr('Saturation'), hsv.saturation, 1, hsv.withSaturation),
              slider(tr('Brightness'), hsv.value, 1, hsv.withValue),
              TextField(
                controller: hex,
                decoration: InputDecoration(prefixText: '#', labelText: tr('Hex')),
                onChanged: (v) {
                  final n = v.length == 6 ? int.tryParse(v, radix: 16) : null;
                  if (n != null) set(() => hsv = HSVColor.fromColor(Color(n | 0xFF000000)));
                },
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, value()), child: Text(tr('Use color'))),
        ],
      );
    }),
  );
}

/// A page file read into memory, for AVIF where Flutter can't open it by path.
@immutable
class AvifFileImage extends ImageProvider<AvifFileImage> {
  final String path;
  const AvifFileImage(this.path);

  static bool wanted(File f) => avifBuilt && f.path.toLowerCase().endsWith('.avif');

  @override
  Future<AvifFileImage> obtainKey(ImageConfiguration c) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(AvifFileImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
      codec: File(path).readAsBytes().then(imageBuffer).then(decode), scale: 1, debugLabel: path);

  @override
  bool operator ==(Object other) => other is AvifFileImage && other.path == path;
  @override
  int get hashCode => path.hashCode;
}
