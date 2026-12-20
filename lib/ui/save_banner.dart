import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/store.dart';
import 'kit/kit.dart' show Palette;
import 'tokens.dart';
import 'widgets.dart';

/// Above every page while one of Hon's files can't be saved or opened, once after a damaged
/// one was replaced, and when sign-ins can't be kept in the keyring. Always the same shape, so the pages under it keep their state.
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
        return Column(children: [
          if (rows.isNotEmpty)
            SafeArea(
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
          Expanded(child: MediaQuery.removePadding(context: context, removeTop: rows.isNotEmpty, child: child)),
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
      color: p.card,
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
