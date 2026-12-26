import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/store.dart';
import 'kit/kit.dart' show Palette;
import 'tokens.dart';
import 'widgets.dart';

/// Over the top of every page while one of Hon's files can't be saved or opened, once after a
/// damaged one was replaced, and when sign-ins can't be kept in the keyring. The page fills the room
/// behind it, so a cover drawn there goes on to the top, and leaves it free as it does the system's
/// status bar. Always the same shape, so the pages under it keep their state.
class SaveBanner extends StatelessWidget {
  final Widget child;
  const SaveBanner({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final stores = app.stores;
    return ListenableBuilder(
      listenable: Listenable.merge([for (final (_, f) in stores) f, app.secrets]),
      builder: (context, _) {
        final rows = [
          for (final (what, f) in stores) ?_row(context, what, f),
          if (app.secrets.problem case final why?)
            _card(context, tr("Sign-ins won't be kept after Hon closes: {reason}.", {'reason': why}),
                TextButton(onPressed: app.secrets.dismissProblem, child: Text(tr('OK')))),
        ];
        return CustomMultiChildLayout(delegate: _Over(), children: [
          LayoutId(
            id: _Part.page,
            child: LayoutBuilder(builder: (context, box) {
              final m = MediaQuery.of(context), top = box is _Under ? box.top : 0.0;
              return MediaQuery(data: m.copyWith(padding: m.padding.copyWith(top: math.max(m.padding.top, top))), child: child);
            }),
          ),
          LayoutId(
            id: _Part.rows,
            child: rows.isEmpty ? const SizedBox(width: double.infinity) : SafeArea(
              bottom: false,
              // Several at once on a small screen scroll, so the page keeps most of it. The gap
              // below stays outside, or a list cut short ends right on the page's controls.
              child: Padding(
                padding: const EdgeInsets.only(bottom: Gaps.min),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 3),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(Gaps.min, Gaps.min, Gaps.min, 0),
                    child: Column(spacing: Gaps.min, children: rows),
                  ),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }

  Widget? _row(BuildContext context, String what, Saved f) {
    final (text, action) = switch (f) {
      Saved(:final unreadable?) => (tr("Couldn't open {what}: {reason}. Hon leaves it as it is.", {'what': what, 'reason': unreadable}), null),
      Saved(:final error?) => (
          tr("Couldn't save {what}: {reason}.", {'what': what, 'reason': error}),
          TextButton(onPressed: () => f.retry().catchError((Object _) {}), child: Text(tr('Retry'))),
        ),
      Saved(recovered: (:final copyFrom?, keptAs: _)) => (
          tr("Couldn't read {what}. Hon opened the copy saved {when} and kept the damaged file.", {'what': what, 'when': timeAgo(copyFrom)}),
          TextButton(onPressed: f.dismissRecovery, child: Text(tr('OK'))),
        ),
      Saved(recovered: (copyFrom: null, keptAs: _)) => (
          tr("Couldn't read {what}. Hon started it empty and kept the damaged file.", {'what': what}),
          TextButton(onPressed: f.dismissRecovery, child: Text(tr('OK'))),
        ),
      _ => (null, null),
    };
    return text == null ? null : _card(context, text, action);
  }

  Widget _card(BuildContext context, String text, Widget? action) {
    final p = Palette(context), theme = Theme.of(context);
    return Material(
      color: p.card.withValues(alpha: .82),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 10, action == null ? 16 : 8, 10),
        child: Row(children: [
          Icon(Icons.error_outline, color: StatusColors.bad(context), size: 20),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          if (action != null) ...[const SizedBox(width: 8), action],
        ]),
      ),
    );
  }
}

enum _Part { rows, page }

/// The page's whole room, and how much of its top the rows cover.
class _Under extends BoxConstraints {
  final double top;
  _Under(super.size, this.top) : super.tight();

  @override
  bool operator ==(Object other) => other is _Under && other.top == top && super == other;
  @override
  int get hashCode => Object.hash(super.hashCode, top);
}

class _Over extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    final rows = layoutChild(_Part.rows, BoxConstraints(minWidth: size.width, maxWidth: size.width, maxHeight: size.height));
    layoutChild(_Part.page, _Under(size, rows.height));
  }

  @override
  bool shouldRelayout(_Over old) => false;
}
