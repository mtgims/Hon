import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/l10n.dart';
import 'chapters.dart';
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'shelf_ui.dart';
import 'tokens.dart';

/// How the rows of a list of chapters look, worked out once for all of them.
class ChapterLook {
  ChapterLook(BuildContext context, {required this.height})
      : p = Palette(context),
        _text = Theme.of(context).textTheme,
        _drawn = DrawnText(context),
        _line = rowLine(context),
        plain = PlainRows.of(context),
        short = PlainRows.shortOf(context);

  /// Of every row, when they're all as tall.
  final double? height;
  final Palette p;
  final TextTheme _text;
  final DrawnText _drawn;
  final ({double thick, double? indent, Color color}) _line;
  final bool plain, short;

  /// Around the name, and what's at the row's end.
  static const _dot = 16.0, _end = 48.0, _gap = 16.0, _icon = 24.0;
  EdgeInsets get _pad => plain ? const EdgeInsets.symmetric(horizontal: 4) : const EdgeInsets.fromLTRB(0, 6, 4, 6);
  double get _before => plain ? 8 : 0;
  int get _nameLines => plain ? 1 : 2;
  BorderRadius? get _round => plain ? BorderRadius.circular(Radii.sm) : null;

  final _icons = <(IconData, Color), TextPainter>{};

  /// As an [Icon] draws it, laid out once for all rows.
  TextPainter _iconOf(IconData icon, Color color) => _icons[(icon, color)] ??= _drawn.painter(
      String.fromCharCode(icon.codePoint),
      TextStyle(
          inherit: false, color: color, fontSize: _icon, fontFamily: icon.fontFamily, package: icon.fontPackage, height: 1, leadingDistribution: TextLeadingDistribution.even),
      scaled: false)
    ..layout();
}

enum _Mark { none, saved, busy, failed, download }

/// What a chapter's row says.
class _Face {
  _Face(Gallery series, this.e, this.look, {required String? now, Selection? sel}) {
    final g = e.gallery, h = app.history.of(g), pages = g.pages > 0 ? g.pages : e.chapter.pages, p = look.p;
    final kept = switch (e.item) { final it? => !it.linked, null => false };
    task = app.downloads.taskFor(g);
    spot = h?.spot;
    done = app.chapters.finished(e);
    readable = app.chapters.readable(e);
    picked = sel?.keys.contains(g.key) ?? false;
    final here = now == g.key, started = now == null ? h != null && !done : here;
    reached = h != null && !done && pages > 0 ? tr('Page {page} of {pages}', {'page': h.page + 1, 'pages': pages}) : '';
    final count = reached.isEmpty && pages > 0 ? plural(pages, '1 page', '{n} pages') : null;
    final posted = e.chapter.posted;
    facts = look.short
        ? count ?? ''
        : [
            if (posted != null && posted.year > 2000) posted.toIso8601String().substring(0, 10),
            if (e.chapter.groups.isNotEmpty) e.chapter.groups.join(', '),
            if (e.chapter.language.isNotEmpty) e.chapter.language.toUpperCase(),
            ?count,
            if (kept) tr('Saved'),
          ].join('  ·  ');
    mark = kept
        ? _Mark.saved
        : switch (task?.status) {
            DlStatus.failed when app.sources[series.source] != null => _Mark.failed,
            null || DlStatus.failed || DlStatus.done => app.sources[series.source] == null ? _Mark.none : _Mark.download,
            _ => _Mark.busy,
          };
    nameStyle = look._text.bodyLarge?.copyWith(
        color: done ? (look.plain ? p.muted : p.done) : readable ? null : p.muted, fontWeight: started ? FontWeight.w600 : null);
    underStyle = look._text.bodySmall?.copyWith(color: done && !look.plain ? p.done : p.muted);
    tint = picked || here
        ? p.s.primaryContainer.withValues(alpha: .45)
        // The one being read, as rows on the page have no lines to find it by.
        : look.plain && started
            ? p.s.onSurface.withValues(alpha: .07)
            : null;
  }
  final ChapterEntry e;
  final ChapterLook look;
  late final DlTask? task;
  late final Spot? spot;
  late final bool done, readable, picked;

  /// How far it's read, and the rest of its second line. Empty: not said.
  late final String reached, facts;
  late final _Mark mark;
  late final TextStyle? nameStyle, underStyle;
  late final Color? tint;

  String get name => e.chapter.label;
  bool get says => reached.isNotEmpty || facts.isNotEmpty;
  List<InlineSpan> get under => [
        if (reached.isNotEmpty) TextSpan(text: reached, style: TextStyle(color: look.p.s.primary)),
        if (reached.isNotEmpty && facts.isNotEmpty) const TextSpan(text: '  ·  '),
        if (facts.isNotEmpty) TextSpan(text: facts),
      ];

  IconData? get icon => switch (mark) {
        _Mark.saved => Icons.download_done,
        _Mark.failed => Icons.replay,
        _Mark.download => Icons.download_outlined,
        _Mark.none || _Mark.busy => null,
      };
  Color get iconColor => mark == _Mark.saved ? look.p.s.primary : look.p.muted;

  /// How much of a download is in; null when that isn't known.
  double? get fetched => switch (task) { final t? when t.done > 0 && t.gallery.pages > 0 => t.done / t.gallery.pages, _ => null };
}

/// A chapter in a list of them. Listens to downloads itself, so a finished page only rebuilds rows on screen.
class ChapterRow extends StatelessWidget {
  final Gallery series;
  final ChapterEntry e;
  final Selection? sel;
  final List<ChapterEntry> shown; // as shown, for "Mark the ones above as read"
  final String? now;
  final void Function(ChapterEntry e, Spot? at)? onRead;
  final ChapterLook look;
  const ChapterRow(this.series, this.e, this.sel, this.shown, {super.key, required this.look, this.now, this.onRead});

  void _read(BuildContext context, Spot? at) => onRead != null ? onRead!(e, at) : unawaited(openChapter(context, series, e, at: at));

  void _tap(BuildContext context, {required bool done, Spot? spot}) {
    final sel = this.sel, k = HardwareKeyboard.instance;
    if (sel != null && k.isShiftPressed) return sel.extendTo(e.gallery.key);
    if (sel != null && (sel.active || k.isControlPressed || k.isMetaPressed)) return sel.toggle(e.gallery.key);
    if (app.chapters.readable(e)) _read(context, done ? chapterStart : spot);
  }

  void _longPress(BuildContext context, {required bool done}) {
    final sel = this.sel;
    haptic();
    if (sel != null && sel.active) return sel.extendTo(e.gallery.key);
    if (sel != null && app.settings.s('detail.chapterLongPress') == 'select') return sel.toggle(e.gallery.key);
    _menu(context, null, done: done);
  }

  void _menu(BuildContext context, Offset? at, {required bool done}) {
    final i = shown.indexOf(e);
    final earlier = i < 0
        ? const <ChapterEntry>[]
        : app.settings.s('detail.chapterOrder') == 'newest' ? shown.sublist(i + 1) : shown.sublist(0, i);
    showActions(context, at: at, [
      MenuAct.header(e.chapter.label),
      if (app.chapters.readable(e)) MenuAct(tr('Read'), () => _read(context, chapterStart), icon: Icons.menu_book, quick: true),
      if (sel != null) MenuAct(tr('Select'), () => sel!.toggle(e.gallery.key), icon: Icons.check_circle_outline, quick: true),
      done
          ? MenuAct(tr('Mark as unread'), () => markChapters(context, series, [e], read: false), icon: Icons.remove_done)
          : MenuAct(tr('Mark as read'), () => markChapters(context, series, [e], read: true), icon: Icons.done_all),
      if (earlier.isNotEmpty) MenuAct(tr('Mark earlier ones as read'), () => markChapters(context, series, earlier, read: true), icon: Icons.playlist_add_check),
      if (e.item case final it? when !it.linked) MenuAct(tr('Delete from disk…'), () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
    ]);
  }

  Widget _end(BuildContext context, _Face f) {
    final p = look.p, icon = f.icon == null ? null : Icon(f.icon, color: f.iconColor);
    if (sel?.active ?? false) {
      // Same size as the buttons it replaces.
      return SizedBox.square(dimension: ChapterLook._end, child: Icon(f.picked ? Icons.check_circle : Icons.radio_button_unchecked, color: f.picked ? p.s.primary : p.muted));
    }
    return switch (f.mark) {
      _Mark.none => SizedBox(width: ChapterLook._end, height: look.plain ? null : ChapterLook._end),
      _Mark.saved => RowIconButton(
          tooltip: tr('Saved'),
          icon: icon!,
          onPressed: () => showActions(context, [
                MenuAct.header(f.name),
                MenuAct(tr('Delete from disk…'), () => deleteItem(context, e.item!), icon: Icons.delete_outline, danger: true),
              ])),
      _Mark.busy => RowIconButton(
          tooltip: tr('Cancel download'),
          icon: SizedBox.square(dimension: 22, child: Spinner(strokeWidth: 2.5, value: f.fetched)),
          onPressed: () => app.downloads.remove(f.task!)),
      _Mark.failed || _Mark.download => RowIconButton(
          tooltip: f.mark == _Mark.failed ? tr('Retry download: {error}', {'error': f.task!.error}) : tr('Download'),
          icon: icon!,
          onPressed: () {
            if (app.downloads.add(e.gallery)) downloadedToLibrary(context, [e.gallery], tr('Chapter queued'));
          }),
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.downloads.part(e.gallery.key)]),
        builder: (context, _) {
          final f = _Face(series, e, look, now: now, sel: sel), plain = look.plain;
          final name = Text(f.name, maxLines: look._nameLines, overflow: TextOverflow.ellipsis, style: f.nameStyle);
          final under = f.says
              ? Text.rich(TextSpan(children: f.under), maxLines: plain ? 1 : null, overflow: plain ? TextOverflow.ellipsis : null, style: f.underStyle)
              : null;
          double wide(Text t) => measureText(context, t.data ?? t.textSpan!.toPlainText(), t.style, maxLines: 1).width;
          return InkWell(
            borderRadius: look._round,
            onTap: f.readable || sel != null ? () => _tap(context, done: f.done, spot: f.spot) : null,
            onLongPress: () => _longPress(context, done: f.done),
            onSecondaryTapUp: (d) => _menu(context, d.globalPosition, done: f.done),
            child: Ink(
              decoration: BoxDecoration(borderRadius: look._round, color: f.tint),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: look.height ?? 0),
                child: Padding(
                  padding: look._pad,
                  child: Row(children: [
                    SizedBox(width: ChapterLook._dot, child: f.done ? null : const Center(child: UnreadDot())),
                    if (!plain)
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, ?under]))
                    else if (look.short && under != null)
                      // The name makes room for how far it's read; the page count goes when the name needs its room.
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, box) => Row(children: [
                            Expanded(child: name),
                            if (f.reached.isNotEmpty || wide(name) + ChapterLook._gap + wide(under) <= box.maxWidth) ...[const SizedBox(width: ChapterLook._gap), under],
                          ]),
                        ),
                      )
                    else ...[
                      Expanded(flex: 3, child: name),
                      if (under != null) ...[
                        const SizedBox(width: ChapterLook._gap),
                        Expanded(flex: 2, child: Align(alignment: AlignmentDirectional.centerEnd, child: under)),
                      ],
                    ],
                    SizedBox(width: look._before),
                    _end(context, f),
                  ]),
                ),
              ),
            ),
          );
        },
      );
}

class UnreadDot extends StatelessWidget {
  const UnreadDot({super.key});
  static const size = 6.0;
  @override
  Widget build(BuildContext context) => Semantics(
        label: tr('Unread'),
        child: Container(width: size, height: size, decoration: BoxDecoration(color: Palette(context).s.primary, shape: BoxShape.circle)),
      );
}

/// A [ChapterRow] that goes by too fast to be used: one object that looks the same, between others
/// of its card. A pull through a long list draws a screen of them in each frame, and the widgets
/// of a [ChapterRow] take most of a frame just to be made.
class PassingChapter extends LeafRenderObjectWidget {
  const PassingChapter(this.series, this.e, {super.key, required this.look, this.now});
  final Gallery series;
  final ChapterEntry e;
  final ChapterLook look;
  final String? now;

  _Face get _face => _Face(series, e, look, now: now);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPassing(_face);
  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) => (renderObject as _RenderPassing).face = _face;
}

class _RenderPassing extends RenderBox {
  _RenderPassing(this._face);
  _Face _face;
  set face(_Face f) {
    _face = f;
    markNeedsLayout();
  }

  ChapterLook get _look => _face.look;
  TextPainter? _name, _under;

  /// Where the second line starts when it's beside the name.
  double _underAt = 0;

  void _clear() {
    _name?.dispose();
    _under?.dispose();
    _name = _under = null;
  }

  @override
  void performLayout() {
    _clear();
    final look = _look, pad = look._pad, plain = look.plain;
    final room = constraints.maxWidth - pad.horizontal - ChapterLook._dot - look._before - ChapterLook._end;
    final name = _name = look._drawn.painter(_face.name, _face.nameStyle, maxLines: look._nameLines, dots: true);
    final under = _under = _face.says ? look._drawn.painter('', _face.underStyle, spans: _face.under, maxLines: plain ? 1 : null, dots: plain) : null;
    if (!plain) {
      name.layout(maxWidth: room);
      under?.layout(maxWidth: room);
      final height = math.max(ChapterLook._end, name.height + (under?.height ?? 0));
      size = constraints.constrain(Size(constraints.maxWidth, 1 + pad.vertical + height));
      return;
    }
    size = constraints.constrain(Size(constraints.maxWidth, look.height!));
    if (under == null) return name.layout(maxWidth: room);
    if (look.short) {
      under.layout();
      name.layout();
      if (_face.reached.isEmpty && name.width + ChapterLook._gap + under.width > room) {
        under.dispose();
        _under = null;
        return name.layout(maxWidth: room);
      }
      name.layout(maxWidth: math.max(0, room - ChapterLook._gap - under.width));
    } else {
      final part = (room - ChapterLook._gap) / 5;
      name.layout(maxWidth: part * 3);
      under.layout(maxWidth: part * 2);
    }
    _underAt = room - under.width;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final look = _look, p = look.p, canvas = context.canvas, pad = look._pad, wide = size.width, fill = Paint();
    // From the start of the line, whichever side that is.
    Rect at(double start, double top, double width, double height) =>
        Rect.fromLTWH(look._drawn.direction == TextDirection.ltr ? start : wide - start - width, top, width, height).shift(offset);
    void text(TextPainter t, double start, double top) {
      final box = at(start, top, t.width, t.height);
      if (!t.didExceedMaxLines) return t.paint(canvas, box.topLeft);
      // As a Text's own: its dots can reach a little over its edge.
      canvas
        ..save()
        ..clipRect(box);
      t.paint(canvas, box.topLeft);
      canvas.restore();
    }


    var top = 0.0;
    if (!look.plain) {
      top = 1;
      canvas.drawRect(offset & size, fill..color = p.card);
      if (p.side case BorderSide(style: BorderStyle.solid, :final color, :final width)) {
        fill.color = color;
        canvas
          ..drawRect(at(0, 0, width, size.height), fill)
          ..drawRect(at(wide - width, 0, width, size.height), fill);
      }
      final (:thick, :indent, :color) = look._line;
      final from = indent ?? 0;
      canvas.drawRect(at(from, (1 - thick) / 2, wide - from, thick), fill..color = color);
    }
    if (_face.tint case final tint?) {
      final box = at(0, top, wide, size.height - top);
      fill.color = tint;
      // Clipped to the row, as an Ink is.
      canvas
        ..save()
        ..clipRect(box);
      look._round == null ? canvas.drawRect(box, fill) : canvas.drawRRect(look._round!.toRRect(box), fill);
      canvas.restore();
    }
    final middle = top + (size.height - top) / 2, start = pad.left + ChapterLook._dot;
    if (!_face.done) canvas.drawCircle(at(pad.left, middle, ChapterLook._dot, 0).center, UnreadDot.size / 2, fill..color = p.s.primary);
    final name = _name!, under = _under;
    if (look.plain || under == null) {
      text(name, start, middle - name.height / 2);
      if (under != null) text(under, start + _underAt, middle - under.height / 2);
    } else {
      final first = middle - (name.height + under.height) / 2;
      text(name, start, first);
      text(under, start, first + name.height);
    }
    final end = at(wide - pad.right - ChapterLook._end, middle, ChapterLook._end, 0).center;
    if (_face.icon case final icon?) {
      look._iconOf(icon, _face.iconColor).paint(canvas, end - const Offset(ChapterLook._icon, ChapterLook._icon) / 2);
    } else if (_face.mark == _Mark.busy) {
      fill
        ..color = p.s.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      canvas.drawArc(Rect.fromCircle(center: end, radius: 11), -math.pi / 2, 2 * math.pi * (_face.fetched ?? .25), false, fill);
    }
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }
}
