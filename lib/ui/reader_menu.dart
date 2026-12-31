part of 'reader_screen.dart';

/// A page's own menu: held by a finger, right-clicked, or opened by key or a screen reader.
mixin _PageMenu on _ReaderBase {
  /// The page under [global], if one is there.
  (ReadChapter, int)? _pageAt(Offset global) {
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hits, global, View.of(context).viewId);
    for (final h in hits.path) {
      if (h.target case RenderMetaData(:final _PageMark metaData)) return (metaData.chapter, metaData.page);
    }
    return null;
  }

  Widget pageHold({required Widget child}) => RawGestureDetector(
        excludeFromSemantics: true,
        gestures: {
          _HoldRecognizer: GestureRecognizerFactoryWithHandlers<_HoldRecognizer>(
              () => _HoldRecognizer(() => !auto), (r) => r.onLongPressStart = (d) => _openAt(d.globalPosition, held: true)),
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              TapGestureRecognizer.new, (r) => r.onSecondaryTapUp = (d) => _openAt(d.globalPosition)),
        },
        child: child,
      );

  void _openAt(Offset global, {bool held = false}) {
    final on = _pageAt(global);
    if (on == null) return;
    if (held) haptic();
    unawaited(_menuFor(on.$1, on.$2, global));
  }

  /// For the page being read.
  void _pageMenu() {
    if (reading.gap != null) return;
    final box = context.findRenderObject()! as RenderBox;
    unawaited(_menuFor(chapter, page, box.localToGlobal(box.size.center(Offset.zero))));
  }

  Future<void> _menuFor(ReadChapter c, int i, Offset at) => showActions(context, at: at, [
        MenuAct.header(tr('Page {page} of {pages}', {'page': i + 1, 'pages': c.count})),
        MenuAct(tr('Save page…'), () => unawaited(_savePage(c, i)), icon: Icons.save_alt),
        if (canShare) MenuAct(tr('Share…'), () => unawaited(_sharePage(c, i)), icon: iosStyle(context) ? Icons.ios_share : Icons.share),
        if (c.pages == null) MenuAct(tr('Load again'), () => unawaited(_loadAgain(c, i)), icon: Icons.refresh),
      ]);

  Future<void> _savePage(ReadChapter c, int i) => _withFile(c, i, (name, bytes, mime) async {
        final to = await saveBytes(name, bytes, mime: mime);
        if (to != null && mounted) toast(context, tr('Saved to {path}', {'path': to}));
      });

  Future<void> _sharePage(ReadChapter c, int i) => _withFile(c, i, (name, bytes, mime) => shareBytes(name, bytes, mime: mime));

  /// [then] gets the page's file as the site sent it, and says itself what came of it.
  Future<void> _withFile(ReadChapter c, int i, Future<void> Function(String name, Uint8List bytes, String mime) then) async {
    try {
      final bytes = await switch (c.pages) {
        final pages? => pages[i].read(),
        null => (image(c, i) as AppImage).bytes(),
      };
      final ext = imageExt(bytes, '');
      await then(pageFileName(c.gallery, i, bytes), bytes, ext.isEmpty ? 'application/octet-stream' : 'image/${ext == 'jpg' ? 'jpeg' : ext}');
    } on Stopped {
      return;
    } on Exception catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  /// Fetched from the site again, for a picture that came broken.
  Future<void> _loadAgain(ReadChapter c, int i) async {
    final page = image(c, i) as AppImage;
    await app.images.forget(page.key);
    if (!mounted) return;
    forgetPage(page);
  }
}

class _PageMark {
  final ReadChapter chapter;
  final int page;
  const _PageMark(this.chapter, this.page);
}

/// A finger held still. A second one is a pinch, so there's no hold; nor while auto-advance runs,
/// which waits for a resting finger.
class _HoldRecognizer extends LongPressGestureRecognizer {
  final bool Function() wanted;
  _HoldRecognizer(this.wanted) : super(supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus, PointerDeviceKind.unknown});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (state == GestureRecognizerState.ready) {
      if (wanted()) super.addAllowedPointer(event);
      return;
    }
    resolve(GestureDisposition.rejected);
  }
}
