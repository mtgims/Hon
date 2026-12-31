import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/page_glow.dart';
import '../core/page_tone.dart';
import '../core/page_trim.dart';
import '../core/reading_mode.dart';
import '../core/settings.dart';
import 'kit/kit.dart';
import 'settings_screen.dart' show OptTile;
import 'widgets.dart';

Opt opt(String key) => options.firstWhere((o) => o.key == key);

/// The borders found so far, for pages shown again. The oldest go past a few thousand, as [fileSizes].
final pageCuts = <ImageProvider, PageCut>{};

/// [page] decoded [width] pixels wide.
ImageProvider smallPage(ImageProvider page, int width) => BoxImage(page, width: width, height: 1 << 20, fit: BoxFit.contain, page: true);

/// The colors of [page], decoded [width] pixels wide; null when it can't be had.
Future<PageColors?> colorsOfPage(ImageProvider page, int width) async {
  final stream = smallPage(page, width).resolve(ImageConfiguration.empty);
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

/// What dims and warms all the reader shows, and with [tone] a title's pages.
ColorFilter? readerColors(Settings s, {String tone = 'original'}) =>
    switch (toneMatrix(tone: tone, dim: s.d('reader.dim') / 100, warm: s.d('reader.warm') / 100)) { final m? => ColorFilter.matrix(m), null => null };

/// [c] as [readerColors] makes it.
Color readerShade(Settings s, Color c) {
  final m = toneMatrix(dim: s.d('reader.dim') / 100, warm: s.d('reader.warm') / 100);
  return m == null ? c : Color.from(alpha: c.a, red: c.r * m[0], green: c.g * m[6], blue: c.b * m[12]);
}

/// The rows a title keeps for itself; [trims] where its pages can be trimmed.
List<Widget> ownLook(Gallery g, {required bool trims}) => [
      if (trims)
        FieldRow(
          key: const ValueKey('own reader.trim'),
          title: opt('reader.trim').label,
          small: true,
          onTap: () => app.settings.pickTrim(g, !app.settings.trimFor(g)),
          control: AppSwitch(value: app.settings.trimFor(g), onChanged: (v) => app.settings.pickTrim(g, v)),
        ),
      OptTile(opt('reader.tone'), key: const ValueKey('own reader.tone'), own: (app.settings.toneFor(g), (v) => app.settings.pickTone(g, v))),
    ];

/// How the pages look, changed while they're in sight.
class PageLook extends StatelessWidget {
  const PageLook(this.gallery, {super.key, required this.trims});
  final Gallery gallery;
  final bool trims;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Section(title: tr('This title'), children: ownLook(gallery, trims: trims)),
          Section(title: tr('All titles'), children: [for (final k in const ['reader.dim', 'reader.warm']) OptTile(opt(k))]),
        ]),
      );
}
