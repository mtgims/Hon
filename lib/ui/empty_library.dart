import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import 'backup_screen.dart' show importBackup;
import 'import_screen.dart' show importActions;
import 'kit/kit.dart';
import 'mihon_screen.dart' show openMihonImport;
import 'navigation.dart';
import 'tokens.dart';

/// What a library, or its downloads, shows before there's anything in it: where to find titles and
/// what can be brought in.
class EmptyLibrary extends StatelessWidget {
  const EmptyLibrary(this.text, {super.key, this.browse = true});
  final String text;
  final bool browse;

  @override
  Widget build(BuildContext context) {
    final desk = isDesktop(context);
    final go = FilledButton.icon(onPressed: () => nav.go('home'), icon: const Icon(Icons.explore_outlined, size: 20), label: Text(tr('Browse')));
    final imports = [
      ...importActions(context),
      MenuAct(tr('Import from Mihon…'), () => openMihonImport(context), icon: Icons.move_to_inbox_outlined),
      MenuAct(tr('Import a full backup…'), () => importBackup(context), icon: Icons.settings_backup_restore),
    ];
    return LayoutBuilder(
      builder: (context, page) => SingleChildScrollView(
        primary: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: page.maxHeight),
          child: Center(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + BarRoom.of(context)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Center(child: _Covers()),
                const SizedBox(height: 20),
                Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 24),
                if (browse) ...[
                  if (desk) Center(child: go) else SizedBox(height: 52, child: go),
                  const SizedBox(height: 24),
                ],
                Section(margin: EdgeInsets.zero, children: [
                  for (final a in imports)
                    FieldRow(
                      title: a.label,
                      leading: Icon(a.icon, size: 22, color: Palette(context).muted),
                      small: true,
                      onTap: a.run,
                      control: Icon(Icons.chevron_right, size: 20, color: Palette(context).muted),
                    ),
                ]),
              ]),
            ),
          ),
        ),
        ),
      ),
    );
  }
}

/// Three covers with nothing on them yet.
class _Covers extends StatelessWidget {
  const _Covers();
  static const _cover = Size(74, 106);

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    Widget cover(Color color, [Widget? child]) => Container(
          width: _cover.width,
          height: _cover.height,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(Radii.sm), border: Border.all(color: p.border)),
          child: child,
        );
    Widget side(double way) => Transform.translate(offset: Offset(46 * way, 6), child: Transform.rotate(angle: .16 * way, child: cover(p.card)));
    return ExcludeSemantics(
      child: SizedBox(
        width: 190,
        height: 124,
        child: Stack(alignment: Alignment.center, children: [
          side(-1),
          side(1),
          cover(p.raised, Icon(Icons.collections_bookmark_outlined, size: 30, color: p.s.primary)),
        ]),
      ),
    );
  }
}
