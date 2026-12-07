import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/shelf.dart';
import 'chapters.dart';
import 'desktop.dart';
import 'gallery_card.dart';
import 'shell.dart';
import 'tokens.dart';
import 'widgets.dart';

String _day(DateTime t) {
  final now = DateTime.now(), today = DateTime(now.year, now.month, now.day), d = DateTime(t.year, t.month, t.day);
  final n = today.difference(d).inDays;
  if (n == 0) return 'Today';
  if (n == 1) return 'Yesterday';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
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
    toast(context, n == 0 ? 'No new chapters' : n == 1 ? '1 new chapter' : '$n new chapters');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, app.history, app.downloads, app.library]),
        builder: (context, _) {
          final shelf = app.shelf, run = shelf.checking;
          final rows = <Object>[];
          String? day;
          for (final u in shelf.updates) {
            final e = shelf[u.key];
            if (e == null) continue;
            final d = _day(u.at);
            if (d != day) rows.add(day = d);
            rows.add((update: u, entry: e));
          }
          // In the list, not under the title: Updates' title stays the height of every other page's.
          final status = run != null
              ? 'Checking ${run.done} of ${run.total}…'
              : shelf.lastCheck == null
                  ? null
                  : 'Checked ${timeAgo(shelf.lastCheck!)}';
          final p = Palette(context);
          return Pane(
            title: 'Updates',
            actions: [
              run == null
                  ? BarAction(Icons.refresh, 'Check now', _check)
                  : BarAction(Icons.stop_circle_outlined, 'Stop', shelf.stopCheck),
            ],
            body: Column(children: [
              if (run != null) LinearProgressIndicator(value: run.total == 0 ? null : run.done / run.total, minHeight: 2),
              Expanded(
                child: rows.isEmpty
                    ? EmptyState(
                        Icons.new_releases_outlined,
                        shelf.entries.values.any((e) => e.gallery.isSeries)
                            ? 'No new chapters yet.\nSeries in your library are checked ${_every()}.${status == null ? '' : '\n$status.'}'
                            : 'No series in your library yet.\nAdd series with the bookmark button on their page, and their new chapters show up here.',
                        action: run == null && shelf.entries.isNotEmpty ? FilledButton.tonal(onPressed: _check, child: const Text('Check now')) : null)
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
        'off' => 'when you ask (Check now)',
        'start' => 'each time Hon starts',
        '6' => 'every 6 hours',
        '168' => 'once a week',
        _ => 'once a day',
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
      MenuAct(read ? 'Mark unread' : 'Mark read', () => read ? app.history.markUnread([g.key]) : app.history.markRead([g]),
          icon: read ? Icons.remove_done : Icons.done_all),
      if (app.library.byKey[g.key] == null && app.sources.containsKey(series.source))
        MenuAct('Download', () => queueDownloads(context, [g]), icon: Icons.download),
      MenuAct('Open series', () => openDetail(context, series, item: app.library.byKey[series.key]), icon: Icons.info_outline),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final g = _chapter, saved = app.library.byKey[g.key], task = app.downloads.taskFor(g);
    final read = app.history.finished(g);
    final busy = task != null && task.status != DlStatus.done && task.status != DlStatus.failed;
    final Widget trailing = saved != null
        ? Padding(padding: const EdgeInsets.all(12), child: Icon(Icons.download_done, size: 20, color: p.muted))
        : busy
            ? IconButton(
                tooltip: 'Cancel download',
                onPressed: () => app.downloads.remove(task),
                icon: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5, value: task.done == 0 || g.pages == 0 ? null : task.done / g.pages)))
            : IconButton(
                tooltip: 'Download',
                onPressed: app.sources.containsKey(series.source) ? () => app.downloads.add(g) : null,
                icon: const Icon(Icons.download_outlined, size: 20));
    return Builder(
      builder: (context) => GestureDetector(
        onSecondaryTapUp: (d) => _menu(context, d.globalPosition),
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.md),
          onTap: () => openChapter(context, series, ChapterEntry(update.chapter, g, saved)),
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
                  child: SizedBox(width: 42, height: 58, child: GalleryCover(series, item: app.library.byKey[series.key], width: 42)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(series.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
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
