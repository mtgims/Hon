import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/settings.dart' show Settings;
import '../core/shelf.dart';
import '../core/l10n.dart';
import 'chapters.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

String _day(DateTime t) {
  final now = DateTime.now(), today = DateTime(now.year, now.month, now.day), d = DateTime(t.year, t.month, t.day);
  final n = today.difference(d).inDays;
  if (n == 0) return tr('Today');
  if (n == 1) return tr('Yesterday');
  final months = [tr('Jan'), tr('Feb'), tr('Mar'), tr('Apr'), tr('May'), tr('Jun'), tr('Jul'), tr('Aug'), tr('Sep'), tr('Oct'), tr('Nov'), tr('Dec')];
  return '${d.day} ${months[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
}

/// Newest first.
class NewChaptersScreen extends StatefulWidget {
  const NewChaptersScreen({super.key});
  @override
  State<NewChaptersScreen> createState() => _NewChaptersScreenState();
}

class _NewChaptersScreenState extends State<NewChaptersScreen> {
  @override
  void initState() {
    super.initState();
    nav.addListener(_seen);
    app.shelf.addListener(_seen);
    _seen();
  }

  @override
  void dispose() {
    nav.removeListener(_seen);
    app.shelf.removeListener(_seen);
    super.dispose();
  }

  // Opening Updates clears its badge; not during a build.
  void _seen() {
    if (nav.current != 'updates' || app.shelf.unseen == 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && nav.current == 'updates') app.shelf.markSeen();
    });
  }

  Future<void> _check() async {
    final n = await app.checkUpdates();
    if (!mounted || n == null) return;
    toast(context, n == 0 ? tr('No new chapters') : plural(n, '1 new chapter', '{n} new chapters'));
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.shelf, app.shelf.checkProgress, app.history, app.downloads, app.library, for (final k in const ['upd.', 'ui.layout', ...Settings.filterParts]) app.settings.part(k)],
        builder: (context, _) {
          final shelf = app.shelf, run = shelf.checking;
          final rows = <Object>[];
          String? day;
          for (final u in shelf.shownUpdates) {
            final e = shelf[u.key];
            if (e == null) continue;
            final d = _day(u.at);
            if (d != day) rows.add(day = d);
            rows.add((update: u, entry: e));
          }
          // In the list, not under the title: Updates' title stays the height of every other page's.
          final status = run != null
              ? tr('Checking {at} of {n}…', {'at': run.done, 'n': run.total})
              : shelf.lastCheck == null
                  ? null
                  : tr('Checked {when}', {'when': timeAgo(shelf.lastCheck!)});
          final p = Palette(context);
          return Pane(
            title: tr('Updates'),
            actions: [
              run == null
                  ? BarAction(Icons.refresh, tr('Check now'), _check)
                  : BarAction(Icons.stop_circle_outlined, tr('Stop'), shelf.stopCheck),
            ],
            body: Column(children: [
              if (run != null) ProgressBar(value: run.total == 0 ? null : run.done / run.total, height: 2),
              Expanded(
                child: rows.isEmpty
                    ? EmptyState(
                        Icons.new_releases_outlined,
                        shelf.updates.isNotEmpty && shelf.shownUpdates.isEmpty
                            ? tr('Only titles your filters hide')
                            : shelf.entries.values.any((e) => e.gallery.isSeries)
                            ? '${tr('No new chapters yet.\nSeries in your library are checked {when}.', {'when': _every()})}${status == null ? '' : '\n$status.'}'
                            : tr('No series in your library'),
                        action: run == null && shelf.entries.isNotEmpty ? FilledButton.tonal(onPressed: _check, child: Text(tr('Check now'))) : null)
                    : ListView.builder(
                        padding: withBarRoom(context, EdgeInsets.symmetric(horizontal: isDesktop(context) ? 24 : 8, vertical: 8)),
                        itemCount: rows.length + (status == null ? 0 : 1),
                        itemBuilder: (context, i) => switch (status == null ? rows[i] : i == 0 ? (status: status) : rows[i - 1]) {
                          (status: final String t) => Padding(
                              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                              child: Text(t, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted)),
                            ),
                          final String d => Padding(
                              padding: EdgeInsets.fromLTRB(12, i == 0 ? 4 : (i == 1 && status != null ? 10 : 18), 12, 6),
                              child: Text(d, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: p.muted, fontWeight: FontWeight.w700)),
                            ),
                          final ({ShelfUpdate update, ShelfEntry entry}) r => _UpdateRow(r.update, r.entry.gallery, key: ValueKey('${r.update.key}#${r.update.chapter.id}')),
                          _ => const SizedBox.shrink(),
                        },
                      ),
              ),
            ]),
          );
        },
      );

  String _every() => switch (app.settings.s('upd.every')) {
        'off' => tr('when you ask (Check now)'),
        'start' => tr('each time Hon starts'),
        '6' => tr('every 6 hours'),
        '168' => tr('once a week'),
        _ => tr('once a day'),
      };
}

class _UpdateRow extends StatelessWidget {
  final ShelfUpdate update;
  final Gallery series;
  const _UpdateRow(this.update, this.series, {super.key});

  Gallery get _chapter => series.chapterOf(update.chapter);

  void _menu(BuildContext context, [Offset? at]) {
    final g = _chapter, read = app.history.finished(g);
    showActions(context, at: at, [
      MenuAct.header('${series.title} · ${update.chapter.label}'),
      MenuAct(read ? tr('Mark unread') : tr('Mark read'), () => read ? app.history.markUnread([g]) : app.history.markRead([g]),
          icon: read ? Icons.remove_done : Icons.done_all),
      if (app.library.byKey[g.key] == null && app.sources.containsKey(series.source))
        MenuAct(tr('Download'), () => queueDownloads(context, [g]), icon: Icons.download),
      MenuAct(tr('Open series'), () => openDetail(context, series, item: app.library.byKey[series.key]), icon: Icons.info_outline),
    ]);
  }

  // Pages done tell only the task's own part: the screen around it isn't built again for them.
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: app.downloads.part(_chapter.key), builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final g = _chapter, saved = app.library.byKey[g.key], task = app.downloads.taskFor(g);
    final read = app.history.finished(g);
    final busy = task != null && task.status != DlStatus.done && task.status != DlStatus.failed;
    final Widget trailing = saved != null
        ? Padding(padding: const EdgeInsets.all(12), child: Icon(Icons.download_done, size: 20, color: p.muted))
        : busy
            ? IconButton(
                tooltip: tr('Cancel download'),
                onPressed: () => app.downloads.remove(task),
                icon: SizedBox(
                    width: 20,
                    height: 20,
                    child: Spinner(strokeWidth: 2.5, value: task.done == 0 || g.pages == 0 ? null : task.done / g.pages)))
            : IconButton(
                tooltip: tr('Download'),
                onPressed: app.sources.containsKey(series.source) ? () => app.downloads.add(g) : null,
                icon: const Icon(Icons.download_outlined, size: 20));
    return Builder(
      builder: (context) => FilteredRow(
        series,
        where: 'updates',
        cover: GalleryCover(series, item: app.library.byKey[series.key], width: 42),
        onTap: () => openChapter(context, series, ChapterEntry(update.chapter, g, saved)),
        builder: (context, cover, title, onTap) => InkWell(
          borderRadius: BorderRadius.circular(Radii.md),
          onSecondaryTapUp: (d) => _menu(context, d.globalPosition),
          onTap: onTap,
          onLongPress: () {
            haptic();
            _menu(context);
          },
          child: Opacity(
            opacity: read ? .5 : 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  child: SizedBox(width: 42, height: 58, child: cover),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(update.chapter.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
                  ]),
                ),
                trailing,
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
