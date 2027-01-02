import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/found_chapters.dart';
import '../core/models.dart';
import '../core/settings.dart' show Settings;
import '../core/shelf.dart' show ShelfUpdate;
import '../core/l10n.dart';
import 'beside.dart';
import 'chapter_row.dart' show UnreadDot;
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

  /// Rows of several chapters that show each.
  final _unfolded = <String>{};

  void _fold(String key) => setState(() => _unfolded.remove(key) || _unfolded.add(key));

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
        on: [app.shelf, app.shelf.checkProgress, app.history, app.downloads, app.library, for (final k in const ['upd.', 'ui.layout', ...Settings.filterParts, Settings.chapterPart]) app.settings.part(k)],
        builder: (context, _) {
          final shelf = app.shelf, run = shelf.checking;
          final unread = app.settings.b('upd.unread');
          final updates = [
            for (final u in shelf.shownUpdates)
              if (shelf[u.key]?.gallery case final g?)
                if (!unread || !app.history.finished(g.chapterOf(_New.copy(g, u)))) (u, g),
          ];
          final found = [
            for (final f in app.settings.b('upd.bySeries') ? bySeries(updates) : [for (final (u, g) in updates) FoundChapters(g, [u])]) ...[
              _New(f, unfolded: f.single ? null : _unfolded.contains(f.key), onFold: () => _fold(f.key)),
              if (!f.single && _unfolded.contains(f.key))
                for (final one in f.each) _New(one, under: f.at),
            ],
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
                app.history.markRead(_of(found, picked));
                _selection.clear();
              }),
              BarAction(Icons.download, tr('Download'), () {
                queueDownloads(context, _of(found, picked).where(_New.downloadable));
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
                    : _list(context, byDay(found, (n) => n.at), status, more)),
              ),
            ]),
          ),
          );
        },
      );

  /// The chapters of the rows [picked], each once.
  List<Gallery> _of(List<_New> found, List<DayRow> picked) {
    final keys = {for (final r in picked) r.key};
    return {
      for (final n in found)
        if (keys.contains(n.key))
          for (final c in n.chapters) c.key: c,
    }.values.toList();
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

/// A row: what a check found of a series, and its chapters.
class _New {
  _New(this.found, {this.unfolded, this.onFold, this.under});
  final FoundChapters found;

  /// Whether each chapter shows below; null for a single one.
  final bool? unfolded;
  final VoidCallback? onFold;

  /// When the row above it, whose chapter this is, was found.
  final DateTime? under;

  String get key => found.key;
  DateTime get at => under ?? found.at;
  Gallery get series => found.series;

  /// The copy of [u]'s chapter the user reads.
  static Chapter copy(Gallery series, ShelfUpdate u) => app.chapters.copyInUse(series, u.chapter, app.shelf.otherCopiesOf(u));
  late final List<Chapter> _copies = [for (final u in found.found) copy(series, u)];
  late final List<Gallery> chapters = [for (final c in _copies) series.chapterOf(c)];

  bool get read => chapters.every(app.history.finished);

  /// The one a tap reads: the first unread, else the first.
  int get _next => switch (chapters.indexWhere((c) => !app.history.finished(c))) { < 0 => 0, final i => i };
  Chapter get nextChapter => _copies[_next];
  ChapterEntry get _entry {
    final i = _next, c = chapters[i];
    return ChapterEntry(_copies[i], c, app.library.byKey[c.key]);
  }

  static bool downloadable(Gallery c) => app.library.byKey[c.key] == null && app.sources.containsKey(c.source);
  bool get canDownload => chapters.any(downloadable);
  void download(BuildContext context) => queueDownloads(context, chapters.where(downloadable));

  void open(BuildContext context) => openChapter(context, series, _entry);
  void details(BuildContext context) => openDetail(context, series, item: app.library.byKey[series.key]);
  void mark() => read
      ? app.history.markUnread([
          for (final u in found.found)
            for (final c in [u.chapter, ...app.shelf.otherCopiesOf(u)]) series.chapterOf(c),
        ])
      : app.history.markRead(chapters);
  String get foldLabel => unfolded! ? tr('Hide each chapter') : tr('Show each chapter');

  void menu(BuildContext context, [Offset? at]) => showActions(context, at: at, [
        MenuAct.header('${series.title} · ${found.label}'),
        MenuAct(read ? tr('Mark unread') : tr('Mark read'), mark, icon: read ? Icons.remove_done : Icons.done_all),
        if (canDownload) MenuAct(tr('Download'), () => download(context), icon: Icons.download),
        if (unfolded case final on?) MenuAct(foldLabel, onFold, icon: on ? Icons.unfold_less : Icons.unfold_more),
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
        at: at,
        chapter: nextChapter,
        onOpen: () => open(page),
        onMenu: menu,
        cells: (context, cover, name) {
          final p = Palette(context), done = read, style = Theme.of(context).textTheme.bodyMedium;
          final muted = style?.copyWith(color: done ? p.done : p.muted), main = done ? muted : style;
          final dot = SizedBox(width: 14, child: done ? null : const Align(alignment: AlignmentDirectional.centerStart, child: UnreadDot()));
          return [
            under != null ? null : ListColumns.cover(cover, height: ListColumns.height(context) - 4),
            under != null
                ? null
                : Row(children: [
                    dot,
                    Expanded(child: ListColumns.cell(name, main?.copyWith(fontWeight: done ? null : FontWeight.w600))),
                  ]),
            Row(children: [
              if (under != null) dot,
              Expanded(child: ListColumns.cell(found.label, main)),
              if (unfolded != null) _FoldButton(this),
            ]),
            under != null ? null : ListColumns.cell(app.sources[series.source]?.name ?? tr('Local'), muted),
            ListColumns.cell(TimeOfDay.fromDateTime(found.at).format(context), muted),
            _DownloadMark(chapters),
          ];
        },
        main: (context) => PickedHead.button(Icons.play_arrow_rounded, '${tr('Read')}: ${nextChapter.label}', app.chapters.readable(_entry) ? () => open(context) : null),
        buttons: (context) => [
          (read ? tr('Mark unread') : tr('Mark read'), mark),
          if (canDownload) (tr('Download'), () => download(context)),
          (tr('Details'), () => details(context)),
        ],
      );
}

class _FoldButton extends StatelessWidget {
  const _FoldButton(this.of);
  final _New of;

  @override
  Widget build(BuildContext context) => IconButton(
      tooltip: of.foldLabel,
      visualDensity: isDesktop(context) ? VisualDensity.compact : null,
      onPressed: of.onFold,
      icon: Icon(of.unfolded! ? Icons.expand_less : Icons.expand_more, size: 20));
}

enum _Saved { no, busy, yes }

/// Whether [chapters] are all saved, or how far their downloads are.
(_Saved, double?, List<DlTask>) _savedState(List<Gallery> chapters) {
  if (chapters.every((c) => app.library.byKey[c.key] != null)) return (_Saved.yes, null, const []);
  final going = [
    for (final c in chapters)
      if (app.downloads.taskFor(c) case final task? when task.status != DlStatus.done && task.status != DlStatus.failed) task,
  ];
  if (going.isEmpty) return (_Saved.no, null, const []);
  if (chapters.length > 1) {
    final saved = chapters.where((c) => app.library.byKey[c.key] != null).length;
    return (_Saved.busy, saved == 0 ? null : saved / chapters.length, going);
  }
  final task = going.single, pages = chapters.single.pages;
  return (_Saved.busy, task.done == 0 || pages == 0 ? null : task.done / pages, going);
}

class _DownloadMark extends StatelessWidget {
  const _DownloadMark(this.chapters);
  final List<Gallery> chapters;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([for (final c in chapters) app.downloads.part(c.key)]),
        builder: (context, _) {
          final (state, at, _) = _savedState(chapters);
          return switch (state) {
            _Saved.yes => Icon(Icons.download_done, size: 18, color: Palette(context).muted, semanticLabel: tr('Downloaded')),
            _Saved.busy => Center(child: Spinner(size: 16, strokeWidth: 2, value: at)),
            _Saved.no => const SizedBox(),
          };
        },
      );
}

class _UpdateRow extends StatelessWidget {
  final _New found;
  const _UpdateRow(this.found, {super.key});

  Gallery get series => found.series;

  // Pages done tell only the task's own part: the screen around it isn't built again for them.
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: Listenable.merge([for (final c in found.chapters) app.downloads.part(c.key)]), builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final read = found.read, under = found.under != null, label = found.found.label;
    final (state, at, going) = _savedState(found.chapters);
    final Widget download = switch (state) {
      _Saved.yes => Padding(padding: const EdgeInsets.all(12), child: Icon(Icons.download_done, size: 20, color: p.muted)),
      _Saved.busy => IconButton(
          tooltip: tr('Cancel download'),
          onPressed: () => going.forEach(app.downloads.remove),
          icon: SizedBox(width: 20, height: 20, child: Spinner(strokeWidth: 2.5, value: at))),
      _Saved.no => IconButton(
          tooltip: tr('Download'),
          onPressed: found.canDownload ? () => found.chapters.where(_New.downloadable).forEach(app.downloads.add) : null,
          icon: const Icon(Icons.download_outlined, size: 20)),
    };
    return Builder(
      builder: (context) => FilteredRow(
        series,
        where: 'updates',
        cover: under ? const SizedBox() : GalleryCover(series, item: app.library.byKey[series.key], width: 42),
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
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: under ? 0 : 6),
              child: Row(children: [
                if (under)
                  const SizedBox(width: 42)
                else
                  ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    child: SizedBox(width: 42, height: 58, child: cover),
                  ),
                const SizedBox(width: 14),
                Expanded(
                  child: under
                      ? Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium)
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
                        ]),
                ),
                download,
                if (found.unfolded != null) _FoldButton(found),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
