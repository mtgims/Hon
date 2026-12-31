import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import '../core/models.dart';
import '../core/settings.dart' show Settings;
import '../core/shelf.dart';
import 'beside.dart';
import 'browse.dart' show openExtensionPage;
import 'feed.dart' show openCheckButton;
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'library_screen.dart';
import 'navigation.dart';
import 'tokens.dart';
import 'widgets.dart';

/// After asking. Saved galleries stay.
Future<void> cancelAllDownloads(BuildContext? c) async {
  c ??= nav.keys[nav.current]?.currentContext;
  if (c == null || !await _sureToCancel(c, app.downloads.tasks)) return;
  app.downloads.cancelUnfinished();
}

/// Asks when any of [tasks] is unfinished.
Future<bool> _sureToCancel(BuildContext c, Iterable<DlTask> tasks) async {
  final n = tasks.where((t) => t.status != DlStatus.done).length;
  if (n == 0) return false;
  return confirm(c, plural(n, 'Cancel 1 download?', 'Cancel {n} downloads?'), tr('Finished ones stay.'),
      ok: tr('Cancel all'), cancel: tr('Keep them'), danger: true);
}

/// The queue, and everything saved on disk (in the library or not).
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  @override
  void initState() {
    super.initState();
    // Decided once, so the view doesn't jump to Saved when the queue empties under the user.
    nav.downloadsView.value ??= app.downloads.tasks.any((t) => t.status != DlStatus.done) ? 'queue' : 'saved';
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: nav.downloadsView,
        builder: (context, view, _) => view == 'saved'
            ? const LibraryScreen(key: ValueKey('saved'), saved: true)
            : const _QueueScreen(key: ValueKey('queue')),
      );
}

/// Between the queue and what's saved.
class DownloadsSwitch extends StatelessWidget {
  const DownloadsSwitch({super.key, this.status});

  /// Why nothing starts, beside it.
  final String? status;

  static List<(String, String)> _segments() {
    final queued = app.downloads.tasks.where((t) => t.status != DlStatus.done).length;
    return [
      ('queue', queued == 0 ? tr('Queue') : '${tr('Queue')}  $queued'),
      ('saved', '${tr('Saved', const {}, 'downloads')}  ${savedTitles(app.shelf, app.library).length}'),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.library, app.shelf]),
        builder: (context, _) => Align(
          alignment: AlignmentDirectional.centerStart,
          child: _besides(context, status, SizedBox(
            // Full width on a phone; elsewhere a compact switch, not a bar across the page.
            width: MediaQuery.sizeOf(context).width >= 600 ? 360 : double.infinity,
            child: AppSegments(segments: _segments(), selected: nav.downloadsView.value ?? 'queue', onChanged: (v) => nav.downloadsView.value = v),
          )),
        ),
      );
}

Widget _besides(BuildContext context, String? status, Widget child) => status == null
    ? child
    : Row(children: [
        child,
        const SizedBox(width: Gaps.wide),
        Expanded(
            child: Text(status, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette(context).muted))),
      ]);

/// "Downloads" with the switch beside it, in the bar of a desktop page wide enough for both and
/// the page's buttons.
class DownloadsHeading extends StatelessWidget {
  const DownloadsHeading({super.key, this.status});

  /// Why nothing starts, beside the switch.
  final String? status;

  static SwitchHeading<String> _heading() => SwitchHeading(tr('Downloads'),
      segments: DownloadsSwitch._segments(),
      // The queue's count comes and goes.
      room: ['${tr('Queue')}  000'],
      selected: nav.downloadsView.value ?? 'queue',
      onChanged: (v) => nav.downloadsView.value = v);

  static double widthOf(BuildContext context) => _heading().widthIn(context);

  /// The same for the queue and for Saved, whose panel takes some of it, so the switch stays put.
  static bool fits(BuildContext context, double page) => isDesktop(context) && page - Beside.panelOf(page) >= widthOf(context) + 400;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.library, app.shelf]),
        builder: (context, _) => _besides(context, status, SizedBox(width: widthOf(context), child: _heading())),
      );
}

class _QueueScreen extends StatefulWidget {
  const _QueueScreen({super.key});
  @override
  State<_QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<_QueueScreen> {
  String show = 'all';
  final _header = GlobalKey(), _pick = Pick(), _selection = Selection();

  @override
  void dispose() {
    _pick.dispose();
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WidthBuilder(builder: (context, width) => _build(context, width));

  Widget _build(BuildContext context, double width) => ListenableBuilder(
        listenable: app.downloads,
        builder: (context, _) {
          final d = app.downloads, desk = isDesktop(context), inBar = DownloadsHeading.fits(context, width);
          bool open(DlTask t) => t.status == DlStatus.queued || t.status == DlStatus.running || t.status == DlStatus.paused;
          final filters = <String, (String, bool Function(DlTask))>{
            'all': (tr('All'), (_) => true),
            'open': (tr('In progress'), open),
            'failed': (tr('Failed'), (t) => t.status == DlStatus.failed),
            'done': (tr('Finished'), (t) => t.status == DlStatus.done),
          };
          final l = d.tasks.where(filters[show]!.$2).toList();
          final failed = d.tasks.any((t) => t.status == DlStatus.failed), finished = d.tasks.any((t) => t.status == DlStatus.done);
          final unfinished = d.tasks.any((t) => t.status != DlStatus.done);
          final tools = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const DownloadsSwitch(),
            const SizedBox(height: 10),
            Align(
            alignment: Alignment.centerLeft,
            child: ChipRow([
              for (final f in filters.entries)
                ChoiceChip(
                  label: Text('${f.value.$1}  ${d.tasks.where(f.value.$2).length}'),
                  selected: show == f.key,
                  onSelected: (_) => setState(() => show = f.key),
                ),
            ]),
          ),
          ]);
          final wanting = [for (final MapEntry(:key, :value) in d.wanting.entries) _Wanting(key, value)];
          final header = desk ? null : PaneHeader(key: _header, child: tools);
          MenuButton filter({bool named = false}) => MenuButton(Icons.filter_list, tr('Show: {what}', {'what': filters[show]!.$1}), label: named ? filters[show]!.$1 : null, () => [
                for (final f in filters.entries)
                  MenuAct(f.value.$1, () => setState(() => show = f.key), checked: show == f.key, hint: '${d.tasks.where(f.value.$2).length}'),
              ]);
          final status = app.library.away != null ? '${app.library.whyAway()}' : d.diskFull ? tr('Paused: the disk is full') : d.paused ? tr('Paused') : null;
          return Pane(
            title: tr('Downloads'),
            heading: inBar ? DownloadsHeading(status: status) : null,
            // On a computer beside the switch: a narrow page's bar has no room for it.
            subtitle: desk ? null : status,
            actions: [
              if (desk) filter(named: true),
              BarAction(d.paused ? Icons.play_arrow : Icons.pause, d.paused ? tr('Resume all') : tr('Pause all'), () => d.setPaused(!d.paused)),
              if (desk) BarAction(Icons.cleaning_services_outlined, tr('Clear finished'), finished ? d.clearDone : null),
              MenuButton(moreIcon(context), tr('More'), () => [
                    MenuAct(tr('Retry failed'), failed ? d.retryFailed : null, icon: Icons.replay),
                    if (!desk) MenuAct(tr('Clear finished'), finished ? d.clearDone : null, icon: Icons.cleaning_services_outlined),
                    MenuAct(tr('Cancel all…'), unfinished ? () => cancelAllDownloads(context) : null, icon: Icons.cancel_outlined, danger: true),
                  ]),
            ],
            toolbar: !desk ? tools : inBar ? null : DownloadsSwitch(status: status),
            header: header == null ? null : _header,
            compact: [filter()],
            body: desk
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // Many sites scroll by themselves, or they would leave the list no room.
                    if (wanting.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 220),
                        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 12, 24, 4), child: Column(spacing: Gaps.min, children: wanting)),
                      ),
                    Expanded(child: l.isEmpty ? EmptyState(Icons.download_outlined, tr('No downloads here')) : _Table(l, width - 48, pick: _pick, selection: _selection)),
                  ])
                // Same list empty or not, so the header (and its switch) keeps its parent.
                : ListView.separated(
                    padding: withBarRoom(context, const EdgeInsets.only(bottom: 12)),
                    itemCount: (l.isEmpty ? 1 : l.length) + 1 + wanting.length,
                    separatorBuilder: (_, i) => SizedBox(height: i < 1 ? 0 : 8),
                    itemBuilder: (_, at) => at == 0
                        ? header!
                        : at <= wanting.length
                        ? Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: wanting[at - 1])
                        : l.isEmpty
                            ? Padding(padding: const EdgeInsets.only(top: 80), child: EmptyState(Icons.download_outlined, tr('No downloads here')))
                            : _Row(l[at - 1 - wanting.length]),
                  ),
          );
        },
      );
}

/// What a source wants from the user before its downloads go on, and the way there.
class _Wanting extends StatelessWidget {
  const _Wanting(this.source, this.what);
  final String source, what;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme.bodyMedium, src = app.sources[source], check = what == 'browserCheck';
    final site = {'site': src?.name ?? source}, says = check ? tr('{site} needs a browser check', site) : tr('{site} needs a sign-in', site);
    void again() => app.downloads.tryAgain(source);
    return Material(
      color: p.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: KeepWords(
          // On one line, or the buttons go under it.
          need: measureText(context, says, text, maxLines: 1).width,
          lead: Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: Icon(check ? Icons.verified_user_outlined : Icons.login, size: 20, color: p.muted)),
          main: Text(says, style: text),
          side: Wrap(alignment: WrapAlignment.end, spacing: Gaps.min, children: [
            TextButton(onPressed: again, child: Text(tr('Try again'))),
            // Where Hon can't show the check, its cookies are pasted on the extension's page.
            if (check && app.web.missing == null)
              openCheckButton(source, again)
            else if (src != null)
              FilledButton(onPressed: () => openExtensionPage(context, src), child: Text(check ? tr('Extension settings') : tr('Sign in…'))),
          ]),
        ),
      ),
    );
  }
}

/// How a download is going.
String _state(BuildContext context, DlTask t) {
  final total = t.gallery.pages;
  return switch (t.status) {
    // A series is asked for its chapters first.
    DlStatus.running => total == 0 ? tr('Starting…') : tr('{done} of {n} pages', {'done': t.done, 'n': total}),
    DlStatus.queued when app.downloads.waitsForWifi(t) => tr('Waiting for Wi-Fi'),
    DlStatus.queued when app.downloads.wants(t) == 'login' => tr('Needs a sign-in'),
    DlStatus.queued when app.downloads.wants(t) != null => tr('Needs a browser check'),
    DlStatus.queued => switch (app.downloads.waitsUntil(t)) {
        final u? => tr('The site asks to wait until {time}', {'time': TimeOfDay.fromDateTime(u).format(context)}),
        null => tr('Waiting'),
      },
    DlStatus.paused => tr('Paused'),
    DlStatus.failed => t.error.isEmpty ? tr('Failed') : t.error,
    DlStatus.done => [
        plural(total, '1 page saved', '{n} pages saved'),
        if (t.cutPages.isNotEmpty) plural(t.cutPages.length, 'page {pages} is cut off on the site', 'pages {pages} are cut off on the site', {'pages': t.cutPages.join(', ')}),
      ].join(', '),
  };
}

/// What a waiting one can do.
List<MenuAct> _waiting(DlTask t) => [
      if (app.downloads.waitsForWifi(t)) MenuAct(tr('Download now'), () => app.downloads.now(t), icon: Icons.download),
      if (app.downloads.canMove(t)) ...[
        MenuAct(tr('Download first'), () => app.downloads.move([t], first: true), icon: Icons.vertical_align_top),
        MenuAct(tr('Download last'), () => app.downloads.move([t], first: false), icon: Icons.vertical_align_bottom),
      ],
    ];

LibraryItem? _saved(DlTask t) => t.status == DlStatus.done ? app.library.byKey[t.gallery.key] : null;

/// Pause, resume or read, and out of the list.
List<Widget> _buttons(BuildContext context, DlTask t) {
  final d = app.downloads, item = _saved(t);
  Widget button(String tip, IconData icon, VoidCallback run) => IconButton(tooltip: tip, icon: Icon(icon, size: 20), onPressed: run);
  return [
    switch (t.status) {
      DlStatus.running || DlStatus.queued => button(tr('Pause'), Icons.pause, () => d.pause(t)),
      DlStatus.paused => button(tr('Resume'), Icons.play_arrow, () => d.resume(t)),
      DlStatus.failed => button(tr('Retry'), Icons.replay, () => d.resume(t)),
      DlStatus.done => item == null ? const SizedBox.shrink() : button(tr('Read'), Icons.menu_book, () => openReader(context, t.gallery, item: item)),
    },
    button(tr('Remove from list'), Icons.close, () => d.remove(t)),
  ];
}

/// A phone's or a tablet's.
class _Row extends StatelessWidget {
  const _Row(this.t);
  final DlTask t;

  @override
  Widget build(BuildContext context) => Watch(
        // Pages done tell only their task: its row is built again, not the list.
        on: [app.downloads.part(t.gallery.key), app.settings.part('dl.autoMetered'), app.settings.part('grid.titleLang'), app.settings.part('theme.borders')],
        builder: (context, _) {
          final p = Palette(context), text = Theme.of(context).textTheme, total = t.gallery.pages, small = text.bodySmall;
          final source = app.sources[t.gallery.source]?.name ?? '', state = _state(context, t);
          final (icon, color) = switch (t.status) {
            DlStatus.running => (Icons.downloading, p.s.primary),
            DlStatus.queued => (Icons.schedule, p.muted),
            DlStatus.paused => (Icons.pause_circle_outline, p.muted),
            DlStatus.failed => (Icons.error_outline, p.s.error),
            DlStatus.done => (Icons.check_circle_outline, p.s.primary),
          };
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Material(
              color: p.card,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
              child: InkWell(
                onTap: () => openDetail(context, t.gallery),
                onLongPress: () {
                  haptic();
                  showGalleryMenu(context, t.gallery, extra: _waiting(t));
                },
                onSecondaryTapUp: (e) => showGalleryMenu(context, t.gallery, at: e.globalPosition, extra: _waiting(t)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  child: KeepWords(
                    // The source and how it's going, on a line each. An error is as long as it is.
                    need: [source, if (t.status != DlStatus.failed && t.cutPages.isEmpty) state].map((s) => measureText(context, '$s  ·', small, maxLines: 1).width).reduce(math.max),
                    lead: Padding(padding: const EdgeInsetsDirectional.only(end: 14), child: Icon(icon, color: color)),
                    main: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        TitleText(displayTitle(t.gallery), maxLines: 2, style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 3),
                        Text('$source  ·  $state', maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: small?.copyWith(color: t.status == DlStatus.failed ? p.s.error : p.muted)),
                        if (t.status == DlStatus.running) ...[
                          WaitLine(app.sources[t.gallery.source], textAlign: TextAlign.start, style: small?.copyWith(color: p.muted)),
                          Padding(
                              padding: const EdgeInsets.only(top: 7, right: 8),
                              child: ProgressBar(value: total > 0 ? t.done / total : null, height: 5, radius: BorderRadius.circular(Radii.xs))),
                        ],
                      ]),
                    side: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8),
                      child: Row(mainAxisSize: MainAxisSize.min, children: _buttons(context, t)),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}

/// A computer's queue: a row can be picked, and several to pause, resume or remove together.
class _Table extends StatelessWidget {
  const _Table(this.tasks, this.width, {required this.pick, required this.selection});
  final List<DlTask> tasks;
  final double width;
  final Pick pick;
  final Selection selection;

  static List<ListColumn> get _columns => [
        const ListColumn('', width: ListColumns.thumb),
        ListColumn(tr('Title')),
        ListColumn(tr('Chapter'), width: 120),
        ListColumn(tr('Progress'), width: 150, from: 700),
        ListColumn(tr('Status')),
        ListColumn(tr('Source'), width: 140, from: 860),
        const ListColumn('', width: 80),
      ];

  /// The series a chapter's gallery is of, whose cover and name its row has.
  static final _series = Expando<Gallery>();
  static Gallery _titleOf(Gallery g) => g.chapter.isEmpty ? g : _series[g] ??= g.series;

  void _open(BuildContext context, DlTask t) => switch (_saved(t)) {
        final item? => openReader(context, t.gallery, item: item),
        null => openDetail(context, t.gallery),
      };

  void _menu(BuildContext context, DlTask t, Offset? at) {
    final d = app.downloads;
    showGalleryMenu(context, t.gallery, at: at, extra: [
      ..._waiting(t),
      if (t.status == DlStatus.running || t.status == DlStatus.queued) MenuAct(tr('Pause'), () => d.pause(t), icon: Icons.pause),
      if (t.status == DlStatus.paused) MenuAct(tr('Resume'), () => d.resume(t), icon: Icons.play_arrow),
      if (t.status == DlStatus.failed) MenuAct(tr('Retry'), () => d.resume(t), icon: Icons.replay),
      MenuAct(tr('Remove from list'), () => d.remove(t), icon: Icons.close),
    ]);
  }

  List<Widget> _actions(BuildContext context) {
    final d = app.downloads, l = [for (final t in tasks) if (selection.keys.contains(t.gallery.key)) t];
    final going = [for (final t in l) if (t.status == DlStatus.running || t.status == DlStatus.queued) t];
    final stopped = [for (final t in l) if (t.status == DlStatus.paused || t.status == DlStatus.failed) t];
    final waiting = [for (final t in going) if (d.canMove(t)) t];
    void move({required bool first}) {
      selection.clear();
      d.move(waiting, first: first);
    }

    void each(List<DlTask> l, void Function(DlTask) run) {
      selection.clear();
      l.forEach(run);
    }

    return [
      if (going.isNotEmpty) BarAction(Icons.pause, tr('Pause'), () => each(going, d.pause)),
      if (stopped.isNotEmpty) BarAction(Icons.play_arrow, tr('Resume'), () => each(stopped, d.resume)),
      if (waiting.isNotEmpty) ...[
        BarAction(Icons.vertical_align_top, tr('Download first'), () => move(first: true)),
        BarAction(Icons.vertical_align_bottom, tr('Download last'), () => move(first: false)),
      ],
      BarAction(Icons.close, tr('Remove from list'), () async {
        if (l.any((t) => t.status != DlStatus.done) && !await _sureToCancel(context, l)) return;
        each(l, d.remove);
      }),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final table = ListColumns(_columns, width), height = ListColumns.height(context);
    selection.list([for (final t in tasks) t.gallery.key]);
    return ListenableBuilder(
      // What the selected ones are doing decides their buttons.
      listenable: app.downloads,
      builder: (context, _) => SelectionScope(
        selection: selection,
        actions: _actions,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          table.head(context),
          Expanded(
            child: Builder(builder: (context) => ListView.builder(
              padding: withBarRoom(context, const EdgeInsets.fromLTRB(24, 0, 24, 16)),
              itemExtent: height,
              itemCount: tasks.length,
              itemBuilder: (context, i) {
                final t = tasks[i], g = _titleOf(t.gallery);
                return Watch(key: ValueKey(t.gallery.key), on: [for (final k in const [...Settings.filterParts, 'grid.']) app.settings.part(k)], builder: (context, _) => GalleryCard(
                  g,
                  where: 'library',
                  item: app.library.byKey[g.key],
                  selection: selection,
                  pick: pick,
                  pickAs: (t.gallery.key, t),
                  onOpen: () => _open(context, t),
                  onMenu: (at) => _menu(context, t, at),
                  row: (context, cover, name) => ListenableBuilder(
                    listenable: app.downloads.part(t.gallery.key),
                    builder: (context, _) => table.row(_cells(context, t, cover, name)),
                  ),
                ));
              },
            )),
          ),
        ]),
      ),
    );
  }

  List<Widget?> _cells(BuildContext context, DlTask t, Widget cover, String name) {
    final p = Palette(context), style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: p.muted);
    final source = app.sources[t.gallery.source], total = t.gallery.pages, failed = t.status == DlStatus.failed;
    final state = _state(context, t);
    final says = Tooltip(message: failed || t.cutPages.isNotEmpty ? state : '', child: ListColumns.cell(state, failed ? style?.copyWith(color: p.s.error) : muted));
    return [
      ListColumns.cover(cover, height: ListColumns.height(context) - 4),
      ListColumns.cell(name, style?.copyWith(fontWeight: FontWeight.w600)),
      ListColumns.cell(t.gallery.isSeries ? tr('All chapters') : t.gallery.chapterTitle, style),
      t.status == DlStatus.done
          ? null
          : ProgressBar(
              value: total > 0 ? t.done / total : t.status == DlStatus.running ? null : 0,
              color: switch (t.status) { DlStatus.failed => p.s.error, DlStatus.paused => p.muted, _ => null },
              height: 4,
              radius: BorderRadius.circular(Radii.xs)),
      t.status == DlStatus.running ? WaitLine(source, textAlign: TextAlign.start, maxLines: 1, style: muted, or: says) : says,
      ListColumns.cell(source?.name ?? '', muted),
      Row(children: [for (final b in _buttons(context, t)) SizedBox.square(dimension: 40, child: b)]),
    ];
  }
}
