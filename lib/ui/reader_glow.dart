import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/page_glow.dart';
import '../core/reading.dart';
import 'tokens.dart';
import 'widgets.dart';

/// One or more pictures drawn as light around pages, coming in once they are ready.
class Glow {
  final List<ui.Image> images;
  final AnimationController fade;
  Glow(this.images, this.fade);

  void _dispose() {
    fade.dispose();
    for (final i in images) {
      i.dispose();
    }
  }
}

/// The glows of the reader's pages, made from small copies of them when first asked for. Tells its
/// listeners when one is there or coming in.
class Glows extends ChangeNotifier {
  Glows(this.vsync, {required this.page, required this.tone});
  final TickerProvider vsync;
  final ImageProvider Function(ReadChapter chapter, int page) page;
  final GlowTone Function(ReadChapter chapter) tone;

  static const _keep = 6;
  final _made = <Object, Glow>{};
  final _making = <Object>{};
  bool _gone = false;

  /// Between [above]'s last page and [below]'s first: the wash, [above]'s edge and [below]'s.
  Glow? between(ReadChapter above, ReadChapter below) {
    if (above.count == 0 || below.count == 0) return null;
    final t = tone(below);
    return _of((above, below, t), [(above, above.count - 1), (below, 0)],
        (p) => glowsBetween(p[0], p[1], t));
  }

  /// Behind page [i].
  Glow? behind(ReadChapter c, int i) {
    if (i >= c.count) return null;
    final t = tone(c);
    return _of((c, i, t), [(c, i)], (p) => glowsBehind(p[0], t));
  }

  Glow? _of(Object key, List<(ReadChapter, int)> pages, Future<List<Uint8List>> Function(List<PageColors>) paint) {
    final made = _made.remove(key);
    if (made != null) return _made[key] = made;
    if (_making.add(key)) unawaited(_make(key, pages, paint));
    return null;
  }

  Future<void> _make(Object key, List<(ReadChapter, int)> pages, Future<List<Uint8List>> Function(List<PageColors>) paint) async {
    try {
      final colors = <PageColors>[];
      for (final (c, i) in pages) {
        final got = await _colors(page(c, i));
        if (got == null || _gone) return;
        colors.add(got);
      }
      final images = [for (final px in await paint(colors)) await _picture(px)];
      if (_gone) {
        for (final i in images) {
          i.dispose();
        }
        return;
      }
      final glow = Glow(images, AnimationController(vsync: vsync, duration: Motion.slow, value: Motion.on ? 0 : 1));
      _made[key] = glow;
      if (_made.length > _keep) _made.remove(_made.keys.first)!._dispose();
      glow.fade
        ..addListener(notifyListeners)
        ..forward();
      notifyListeners();
    } finally {
      _making.remove(key);
    }
  }

  static Future<ui.Image> _picture(Uint8List px) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, glowSize, glowSize, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  /// The page decoded small; null when it can't be had.
  static Future<PageColors?> _colors(ImageProvider page) async {
    final stream = BoxImage(page, width: 48, height: 1 << 20, fit: BoxFit.contain, page: true).resolve(ImageConfiguration.empty);
    final done = Completer<ui.Image?>();
    final listener = ImageStreamListener((info, _) {
      if (!done.isCompleted) done.complete(info.image.clone());
      info.dispose();
    }, onError: (_, _) {
      if (!done.isCompleted) done.complete(null);
    });
    stream.addListener(listener);
    final image = await done.future;
    stream.removeListener(listener);
    if (image == null) return null;
    try {
      final px = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      return px == null ? null : PageColors(px.buffer.asUint8List(px.offsetInBytes, px.lengthInBytes), image.width, image.height);
    } finally {
      image.dispose();
    }
  }

  @override
  void dispose() {
    _gone = true;
    for (final g in _made.values) {
      g._dispose();
    }
    _made.clear();
    super.dispose();
  }
}

void drawGlow(Canvas canvas, ui.Image image, Rect to, double opacity) => canvas.drawImageRect(
    image,
    Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
    to,
    Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(0, 0, 0, opacity));

/// A page's glow filling the reader behind it, [opacity] strong.
class GlowBehind extends CustomPainter {
  final Glow? Function() glow;
  final Animation<double> opacity;
  GlowBehind(this.glow, this.opacity, Listenable glows) : super(repaint: Listenable.merge([glows, opacity]));

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity.value == 0) return;
    if (glow() case final g?) drawGlow(canvas, g.images.first, Offset.zero & size, opacity.value * g.fade.value);
  }

  @override
  bool shouldRepaint(GlowBehind old) => true;
}
