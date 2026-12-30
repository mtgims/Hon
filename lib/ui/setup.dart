import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import 'kit/kit.dart';
import 'tokens.dart';

/// One question that fills the window: a column in the middle where there's room for it, with
/// [next] under the thumb on phones.
class SetupPage extends StatelessWidget {
  const SetupPage(
      {super.key, required this.title, required this.children, this.next, this.busy = false, this.onBack, this.back, this.other, this.step = 0, this.steps = 1});

  final String title;
  final List<Widget> children;

  /// Null until there's an answer.
  final VoidCallback? next;
  final bool busy;

  /// [back] names it where it's a button; “Back” otherwise.
  final VoidCallback? onBack;
  final String? back;

  /// Another way on.
  final (String, VoidCallback)? other;
  final int step, steps;

  static bool roomy(BuildContext context) => isDesktop(context) || isTablet(context);

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), wide = roomy(context);
    final head = Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const HonMark(size: 56),
          const Spacer(),
          if (steps > 1) _Steps(step, steps),
        ]),
        const SizedBox(height: 20),
        Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
      ]),
    );
    final go = FilledButton(
      onPressed: busy ? null : next,
      // Over the label, which keeps the button's size.
      child: Stack(alignment: Alignment.center, children: [
        Opacity(opacity: busy ? 0 : 1, child: Text(tr('Continue'))),
        if (busy) const Spinner(size: 18),
      ]),
    );
    final Widget? more = switch (other) {
      (final label, final run) => TextButton(onPressed: busy ? null : run, child: Text(label)),
      null => null,
    };
    final goBack = busy ? null : onBack;
    return PopScope(
      canPop: onBack == null && !busy,
      onPopInvokedWithResult: (popped, _) => popped || busy ? null : onBack?.call(),
      child: Scaffold(
      backgroundColor: p.page,
      body: SafeArea(
        child: wide
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      head,
                      // As tall for two answers as for three, so the title stays put from step to step.
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 210),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                      ),
                      const SizedBox(height: 24),
                      Row(children: [
                        if (onBack != null) TextButton(onPressed: goBack, child: Text(back ?? tr('Back'))),
                        Expanded(child: more == null ? const SizedBox() : Align(alignment: AlignmentDirectional.centerStart, child: more)),
                        const SizedBox(width: Gaps.wide),
                        go,
                      ]),
                    ]),
                  ),
                ),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // Its room is there on every step, so the page doesn't move between them.
                SizedBox(height: 56, child: onBack == null ? null : Align(alignment: AlignmentDirectional.centerStart, child: BackButton(onPressed: goBack))),
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 16), children: [head, ...children]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (more != null) ...[more, const SizedBox(height: Gaps.min)],
                    SizedBox(height: 52, child: go),
                  ]),
                ),
              ]),
      ),
      ),
    );
  }
}

class _Steps extends StatelessWidget {
  const _Steps(this.at, this.of);
  final int at, of;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return ExcludeSemantics(
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < of; i++)
          Container(
            width: 20,
            height: 4,
            margin: const EdgeInsetsDirectional.only(start: 6),
            decoration: ShapeDecoration(color: i <= at ? p.s.primary : p.raised, shape: const StadiumBorder()),
          ),
      ]),
    );
  }
}

/// One answer among a few. [tall]: its icon over its text, for answers side by side.
class SetupChoice extends StatelessWidget {
  const SetupChoice({super.key, required this.title, this.help = '', this.icon, required this.selected, this.onTap, this.tall = false});
  final String title, help;
  final IconData? icon;
  final bool selected, tall;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), ink = selected ? p.s.primary : p.muted;
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(sectionRadius(context)), side: BorderSide(color: selected ? p.s.primary : p.border, width: selected ? 2 : 1));
    final mark = Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 22, color: ink);
    final image = icon == null ? null : Icon(icon, size: 24, color: ink);
    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, style: RowText.title(context)?.copyWith(fontWeight: FontWeight.w600)),
      if (help.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(help, style: RowText.help(context))),
    ]);
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: selected ? Color.alphaBlend(p.s.primary.withValues(alpha: .1), p.card) : p.card,
          shape: shape,
          child: InkWell(
            customBorder: shape,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: tall
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [?image, const Spacer(), mark]),
                      const SizedBox(height: 16),
                      text,
                    ])
                  : Row(children: [
                      if (image != null) ...[image, const SizedBox(width: 16)],
                      Expanded(child: text),
                      const SizedBox(width: 16),
                      mark,
                    ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// [SetupChoice]s one under another, or [beside] each other and equally tall.
class SetupChoices extends StatelessWidget {
  const SetupChoices(this.choices, {super.key, this.beside = false});
  final List<Widget> choices;
  final bool beside;

  @override
  Widget build(BuildContext context) => beside
      ? IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, c) in choices.indexed) ...[if (i > 0) const SizedBox(width: Gaps.wide), Expanded(child: c)],
          ]),
        )
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (i, c) in choices.indexed) ...[if (i > 0) const SizedBox(height: Gaps.min), c],
        ]);
}

/// Hon's open book, from docs/logo/mark-small.svg.
class HonMark extends StatelessWidget {
  const HonMark({super.key, required this.size});
  final double size;
  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: const _Mark());
}

class _Mark extends CustomPainter {
  const _Mark();

  @override
  void paint(Canvas canvas, Size size) {
    // The drawing itself starts 84 in from the sides of its 512.
    canvas
      ..scale(size.width / 344)
      ..translate(-84, -84);
    final cover = Paint()..color = MarkColors.cover, page = Paint()..color = MarkColors.page;
    canvas
      ..drawPath(
          Path()
            ..moveTo(248, 145)
            ..cubicTo(206, 115, 146, 105, 84, 117)
            ..lineTo(84, 349)
            ..cubicTo(146, 337, 206, 347, 248, 377)
            ..close(),
          cover)
      ..drawPath(
          Path()
            ..moveTo(264, 145)
            ..cubicTo(306, 115, 366, 105, 428, 117)
            ..lineTo(428, 349)
            ..cubicTo(366, 337, 306, 347, 264, 377)
            ..close(),
          page)
      ..drawPath(
          Path()
            ..moveTo(356, 111)
            ..lineTo(390, 111)
            ..lineTo(390, 401)
            ..lineTo(373, 383)
            ..lineTo(356, 401)
            ..close(),
          cover);
  }

  @override
  bool shouldRepaint(_Mark old) => false;
}
