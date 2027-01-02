import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/shelf.dart';
import 'extension_look.dart';
import 'gallery_card.dart' show displayTitle, openDetail;
import 'kit/kit.dart';
import 'move_screen.dart' show openLibraryMove, sourceNameOf;
import 'widgets.dart';

/// The titles whose source didn't answer the last check for new chapters.
Future<void> openUnchecked(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const UncheckedScreen()));

class UncheckedScreen extends StatelessWidget {
  const UncheckedScreen({super.key});

  Future<void> _again(BuildContext context, Iterable<String> keys) async {
    final n = await app.checkUpdates(keys: {...keys});
    if (!context.mounted || n == null) return;
    toast(context, app.shelf.unanswered ? tr('No source answered') : n == 0 ? tr('No new chapters') : plural(n, '1 new chapter', '{n} new chapters'));
  }

  static String _why(BuildContext context, Unchecked u) {
    final why = switch (u.code) {
      'notFound' => tr('Not on the site any more'),
      'login' => tr('Needs a sign-in'),
      'browserCheck' => tr('Needs a browser check'),
      'doubt' => tr('Most chapters missing from its answer'),
      'limit' => tr('The site asked to slow down'),
      'script' || 'load' || 'outOfMemory' => tr('The extension failed'),
      _ => tr('Not answering'),
    };
    return '$why · ${tr('since {when}', {'when': MaterialLocalizations.of(context).formatShortMonthDay(u.since)})}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, app.shelf.checkProgress, app.extensions, app.settings.part('ui.'), app.settings.part('grid.titleLang')]),
        builder: (context, _) {
          final desk = isDesktop(context), all = app.shelf.unchecked, run = app.shelf.checking;
          final by = <String, List<Gallery>>{};
          for (final key in all.keys) {
            final g = app.shelf[key]!.gallery;
            (by[g.source] ??= []).add(g);
          }
          final sources = by.entries.toList()..sort((a, b) => b.value.length - a.value.length);
          final go = Icon(Icons.chevron_right, color: Palette(context).muted);
          return Pane(
            title: tr("Couldn't be checked"),
            onBack: () => Navigator.of(context).maybePop(),
            actions: [
              if (run != null)
                BarAction(Icons.stop_circle_outlined, tr('Stop'), app.shelf.stopCheck)
              else if (all.isNotEmpty)
                BarAction(Icons.refresh, tr('Try again'), () => unawaited(_again(context, all.keys))),
            ],
            body: Column(children: [
              if (run != null) ProgressBar(value: run.total == 0 ? null : run.done / run.total, height: 2),
              Expanded(
                child: all.isEmpty
                    ? EmptyState(Icons.done_all, tr('Every title was checked'))
                    : SectionList(
                        padding: withBarRoom(context, EdgeInsets.fromLTRB(desk ? 28 : 16, desk ? 28 : 16, desk ? 28 : 16, 28)),
                        maxWidth: 820,
                        parts: [
                          for (final MapEntry(key: source, value: titles) in sources)
                            LazySection(
                              title: sourceNameOf(source),
                              trailing: TextButton(
                                  onPressed: run == null && app.sources.containsKey(source) ? () => unawaited(_again(context, [for (final g in titles) g.seriesKey])) : null,
                                  child: Text(tr('Try again'))),
                              rows: titles.length + 1,
                              row: (context, i) {
                                if (i == 0) {
                                  return FieldRow(
                                    leading: ExtensionIcon(app.extensions.looksOf(source), size: 32),
                                    leadingWidth: 32,
                                    title: tr('Find another source'),
                                    help: plural(titles.length, '1 title', '{n} titles'),
                                    control: go,
                                    small: true,
                                    onTap: () => openLibraryMove(context, titles: titles, leave: true),
                                  );
                                }
                                final g = titles[i - 1];
                                return FieldRow(
                                  key: ValueKey(g.seriesKey),
                                  title: displayTitle(g),
                                  help: _why(context, all[g.seriesKey]!),
                                  control: go,
                                  small: true,
                                  onTap: () => openDetail(context, g, item: app.library.byKey[g.key]),
                                );
                              },
                            ),
                        ],
                      ),
              ),
            ]),
          );
        },
      );
}
