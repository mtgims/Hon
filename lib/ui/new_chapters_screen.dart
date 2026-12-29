import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/settings.dart' show Settings;
import '../core/shelf.dart';
import '../core/l10n.dart';
import 'beside.dart';
import 'chapters.dart';
import 'day_table.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'unchecked_screen.dart';
import 'widgets.dart';
import 'navigation.dart';

/// Newest first.
class NewChaptersScreen extends StatefulWidget {
  const NewChaptersScreen({super.key});
  @override
  State<NewChaptersScreen> createState() => _NewChaptersScreenState();
}

class _NewChaptersScreenState extends State<NewChaptersScreen> {
  final _pick = Pick(), _selection = Selection();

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
    _pick.dispose();
    _selection.dispose();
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
    toast(context, app.shelf.unanswered ? tr('No source answered') : n == 0 ? tr('No new chapters') : plural(n, '1 new chapter', '{n} new chapters'));
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.shelf, app.shelf.checkProgress, app.history, app.downloads, app.library, for (final k in const ['upd.', 'ui.layout', ...Settings.filterParts]) app.settings.part(k)],
        builder: (context, _) {
          final shelf = app.shelf, run = shelf.checking;
          final unread = app.settings.b('upd.unread');
          final found = [
            for (final u in shelf.shownUpdates)
              if (shelf[u.key]?.gallery case final g?)
                if (!unread || !app.history.finished(g.chapterOf(u.chapter))) _New(u, g),
          ];
          // In the list, not under the title: Updates' title stays the height of every other page's.
          final status = run != null
              ? tr('Checking {at} of {n}…', {'at': run.done, 'n': run.total})
              : shelf.owed
              ? tr('No source answered')
              : shelf.lastCheck == null
                  ? null
                  : tr('Checked {when}', {'when': timeAgo(shelf.lastCheck!)});
          final unchecked = run == null ? shelf.unchecked.length : 0;
          final more = unchecked == 0
              ? null
              : TextButton(onPressed: () => openUnchecked(context), child: Text(plural(unchecked, "1 title couldn't be checked", "{n} titles couldn't be checked")));
          return DayBeside(
            where: 'updates',
            pick: _pick,
            selection: _selection,
            rows: [for (final n in found) n.row(context)],
            columns: _New.columns,
            status: status,
            statusMore: more,
            actions: (context, picked) => [
              BarAction(Icons.done_all, tr('Mark read'), () {
                app.history.markRead([for (final n in _of(found, picked)) n.chapter]);
                _selection.clear();
              }),
              BarAction(Icons.download, tr('Download'), () {
                queueDownloads(context, [for (final n in _of(found, picked)) if (n.canDownload) n.chapter]);
                _selection.clear();
              }),
            ],
            page: (context, table) => Pane(
            clear: table != null,
            title: tr('Updates'),
            actions: [
              if (shelf.updates.isNotEmpty)
                BarAction(unread ? Icons.filter_alt : Icons.filter_alt_outlined, tr('Unread only'), () => app.settings.set('upd.unread', !unread)),
              run == null
                  ? BarAction(Icons.refresh, tr('Check now'), _check)
                  : BarAction(Icons.stop_circle_outlined, tr('Stop'), shelf.stopCheck),
            ],
            body: Column(children: [
              if (run != null) ProgressBar(value: run.total == 0 ? null : run.done / run.total, height: 2),
              Expanded(
                child: table ?? (found.isEmpty
                    ? EmptyState(
                        Icons.new_releases_outlined,
                        unread && shelf.shownUpdates.isNotEmpty
                            ? tr('No unread chapters')
                            : shelf.updates.isNotEmpty && shelf.shownUpdates.isEmpty
                            ? tr('Only titles your filters hide')
                            : shelf.entries.values.any((e) => e.gallery.isSeries)
                            ? '${tr('No new chapters yet.\nSeries in your library are checked {when}.', {'when': _every()})}${status == null ? '' : '\n$status.'}'
                            : tr('No series in your library'),
                        action: run == null && shelf.entries.isNotEmpty
                            ? Column(mainAxisSize: MainAxisSize.min, spacing: Gaps.min, children: [
                                FilledButton.tonal(onPressed: _check, child: Text(tr('Check now'))),
                                ?more,
                              ])
                            : null)
                    : _list(context, byDay(found, (n) => n.update.at), status, more)),
              ),
            ]),
          ),
          );
        },
      );

  Iterable<_New> _of(List<_New> found, List<DayRow> picked) {
    final keys = {for (final r in picked) r.key};
    return found.where((n) => keys.contains(n.key));
  }

  Widget _list(BuildContext context, List<Object> rows, String? status, Widget? more) {
    final head = status == null && more == null ? 0 : 1;
    return ListView.builder(
      padding: withBarRoom(context, EdgeInsets.symmetric(horizontal: isDesktop(context) ? 24 : 8, vertical: 8)),
      itemCount: rows.length + head,
      itemBuilder: (context, i) => switch (i < head ? null : rows[i - head]) {
        null => Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: StatusLine(status, more: more, style: Theme.of(context).textTheme.bodySmall),
          ),
        final DateTime d => DayHeading(d, top: i == 0 ? 4 : (i == head ? 10 : 18)),
        final _New n => _UpdateRow(n, key: ValueKey(n.key)),
        _ => const SizedBox.shrink(),
      },
    );
  }

  String _every() => switch (app.settings.s('upd.every')) {
        'off' => tr('when you ask (Check now)'),
        'start' => tr('each time Hon starts'),
        '6' => tr('every 6 hours'),
        '168' => tr('once a week'),
        _ => tr('once a day'),
      };
}

/// A chapter found by a check, and its series.
class _New {
  _New(this.update, this.series);
  final ShelfUpdate update;
  final Gallery series;

  String get key => '${update.key}#${update.chapter.id}';
  late final Gallery chapter = series.chapterOf(update.chapter);
  bool get read => app.history.finished(chapter);
  bool get canDownload => app.library.byKey[chapter.key] == null && app.sources.containsKey(series.source);
  ChapterEntry get _entry => ChapterEntry(update.chapter, chapter, app.library.byKey[chapter.key]);

  void open(BuildContext context) => openChapter(context, series, _entry);
  void details(BuildContext context) => openDetail(context, series, item: app.library.byKey[series.key]);
  void mark() => read ? app.history.markUnread([chapter]) : app.history.markRead([chapter]);

  void menu(BuildContext context, [Offset? at]) => showActions(context, at: at, [
        MenuAct.header('${series.title} · ${update.chapter.label}'),
        MenuAct(read ? tr('Mark unread') : tr('Mark read'), mark, icon: read ? Icons.remove_done : Icons.done_all),
        if (canDownload) MenuAct(tr('Download'), () => queueDownloads(context, [chapter]), icon: Icons.download),
        MenuAct(tr('Open series'), () => details(context), icon: Icons.info_outline),
      ]);

  static List<ListColumn> get columns => [
        const ListColumn('', width: ListColumns.thumb),
        ListColumn(tr('Title')),
        ListColumn(tr('Chapter'), width: 190),
        ListColumn(tr('Source'), width: 130, from: 640),
        ListColumn(tr('Found'), width: 72, from: 540),
        const ListColumn('', width: 24),
      ];

  DayRow row(BuildContext page) => DayRow(
        key: key,
        gallery: series,
        at: update.at,
        chapter: update.chapter,
        onOpen: () => open(page),
        onMenu: menu,
        cells: (context, cover, name) {
          final p = Palette(context), done = read, style = Theme.of(context).textTheme.bodyMedium;
          final muted = style?.copyWith(color: done ? p.done : p.muted), main = done ? muted : style;
          return [
            ListColumns.cover(cover, height: ListColumns.height(context) - 4),
            Row(children: [
              SizedBox(width: 14, child: done ? null : const Align(alignment: AlignmentDirectional.centerStart, child: UnreadDot())),
              Expanded(child: ListColumns.cell(name, main?.copyWith(fontWeight: done ? null : FontWeight.w600))),
            ]),
            ListColumns.cell(update.chapter.label, main),
            ListColumns.cell(app.sources[series.source]?.name ?? tr('Local'), muted),
            ListColumns.cell(TimeOfDay.fromDateTime(update.at).format(context), muted),
            _DownloadMark(chapter),
          ];
        },
        main: (context) => PickedHead.button(Icons.play_arrow_rounded, '${tr('Read')}: ${update.chapter.label}', app.chapters.readable(_entry) ? () => open(context) : null),
        buttons: (context) => [
          (read ? tr('Mark unread') : tr('Mark read'), mark),
          if (canDownload) (tr('Download'), () => queueDownloads(context, [chapter])),
          (tr('Details'), () => details(context)),
        ],
      );
}

/// Whether [chapter] is saved, or how far its download is.
class _DownloadMark extends StatelessWidget {
  const _DownloadMark(this.chapter);
  final Gallery chapter;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.downloads.part(chapter.key),
        builder: (context, _) {
          if (app.library.byKey[chapter.key] != null) {
            return Icon(Icons.download_done, size: 18, color: Palette(context).muted, semanticLabel: tr('Downloaded'));
          }
          final task = app.downloads.taskFor(chapter);
          if (task == null || task.status == DlStatus.done || task.status == DlStatus.failed) return const SizedBox();
          return Center(child: Spinner(size: 16, strokeWidth: 2, value: task.done == 0 || chapter.pages == 0 ? null : task.done / chapter.pages));
        },
      );
}

class _UpdateRow extends StatelessWidget {
  final _New found;
  const _UpdateRow(this.found, {super.key});

  Gallery get series => found.series;
  Gallery get _chapter => found.chapter;

  // Pages done tell only the task's own part: the screen around it isn't built again for them.
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: app.downloads.part(_chapter.key), builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final g = _chapter, saved = app.library.byKey[g.key], task = app.downloads.taskFor(g);
    final read = found.read;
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
        onTap: () => found.open(context),
        builder: (context, cover, title, onTap) => InkWell(
          borderRadius: BorderRadius.circular(Radii.md),
          onSecondaryTapUp: (d) => found.menu(context, d.globalPosition),
          onTap: onTap,
          onLongPress: () {
            haptic();
            found.menu(context);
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
                    Text(found.update.chapter.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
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
