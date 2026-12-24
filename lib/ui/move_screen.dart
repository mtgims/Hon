import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/library_move.dart';
import '../core/library_sources.dart';
import '../core/models.dart';
import '../core/versions.dart' show VersionStats, titleKey;
import '../core/work.dart';
import 'best_versions.dart' show CopyRow, SourceName, VersionsScreen, copyWarnings;
import 'extension_look.dart';
import 'gallery_card.dart' show FilteredRow, GalleryCover, openDetail;
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart';

/// A source's name, also once it's uninstalled.
String sourceNameOf(String id) => app.sources[id]?.name ?? '${app.extensions.looksOf(id)['name'] ?? id}';

/// Everything that moves the library's titles to other sources.
Future<void> openMigrate(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MigrateScreen()));

/// Finds the best copies of [titles], and moves those the user leaves ticked; without any, shows
/// the move going on. [leave]: on another source than their own.
Future<void> openLibraryMove(BuildContext context, {Iterable<Gallery> titles = const [], bool leave = false}) {
  if (titles.isNotEmpty) {
    final m = app.libraryMove.value;
    if (m != null && !m.searching && !m.moving && !m.unfinished && !m.canUndo && m.group(MoveState.ready).isEmpty && m.group(MoveState.check).isEmpty) app.endMove();
    app.moveLibrary(titles, leave: leave);
  }
  return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MoveScreen()));
}

/// The whole library, or one of the sources its titles are from.
class MigrateScreen extends StatefulWidget {
  const MigrateScreen({super.key});
  @override
  State<MigrateScreen> createState() => _MigrateScreenState();
}

class _MigrateScreenState extends State<MigrateScreen> {
  late final _sources = LibrarySources(app.shelf, app.sources);

  @override
  void initState() {
    super.initState();
    unawaited(_sources.check());
  }

  @override
  void dispose() {
    _sources.dispose();
    super.dispose();
  }

  List<Gallery> _of([String? source]) => [
        for (final e in app.shelf.entries.values)
          if (source == null ? e.gallery.source != 'local' : e.gallery.source == source) e.gallery,
      ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([_sources, app.shelf, app.libraryMove, app.extensions, app.settings.part('ui.')]),
      builder: (context, _) {
        final desk = isDesktop(context), all = _sources.all;
        String count(int n) => plural(n, '1 title', '{n} titles');
        final go = Icon(Icons.chevron_right, color: Palette(context).muted);
        return Pane(
          title: tr('Migrate library'),
          onBack: () => Navigator.of(context).maybePop(),
          body: all.isEmpty
              ? EmptyState(Icons.published_with_changes, tr('Nothing to move'))
              : SectionList(
                  padding: withBarRoom(context, EdgeInsets.fromLTRB(desk ? 28 : 16, desk ? 28 : 16, desk ? 28 : 16, 28)),
                  maxWidth: 820,
                  parts: [
                    if (app.libraryMove.value case final m?) MoveBanner(m),
                    Section(children: [
                      FieldRow(
                        leading: const Icon(Icons.travel_explore),
                        title: tr('Scan the whole library'),
                        help: '${count(all.fold(0, (n, s) => n + s.titles))} · ${tr("moves only what's better elsewhere")}',
                        control: go,
                        small: true,
                        onTap: () => openLibraryMove(context, titles: _of()),
                      ),
                    ]),
                    LazySection(
                      title: tr('Move everything out of a source'),
                      rows: all.length,
                      row: (context, i) {
                        final s = all[i];
                        return FieldRow(
                          key: ValueKey(s.id),
                          leading: ExtensionIcon(app.extensions.looksOf(s.id), size: 32),
                          leadingWidth: 32,
                          title: sourceNameOf(s.id),
                          help: [
                            count(s.titles),
                            if (s.health == SourceHealth.uninstalled) tr('Uninstalled'),
                            if (s.health == SourceHealth.silent) tr('Not answering'),
                          ].join(' · '),
                          control: go,
                          small: true,
                          onTap: () => openLibraryMove(context, titles: _of(s.id), leave: true),
                        );
                      },
                    ),
                  ],
                ),
        );
      });
}

class MoveScreen extends StatelessWidget {
  const MoveScreen({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
      valueListenable: app.libraryMove,
      builder: (context, move, _) => move != null
          ? _Review(move, key: ObjectKey(move))
          : Pane(title: tr('Migrate library'), onBack: () => Navigator.of(context).maybePop(), body: EmptyState(Icons.published_with_changes, tr('Nothing to move'))));
}

/// "about 12 min left", while it compares.
String? _left(LibraryMove move) => switch (move.left) {
      null => null,
      final d when d.inMinutes >= 90 => tr('about {n} h left', {'n': (d.inMinutes / 60).round()}),
      final d => tr('about {n} min left', {'n': d.inMinutes + 1}),
    };

class _Review extends StatefulWidget {
  final LibraryMove move;
  const _Review(this.move, {super.key});
  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  LibraryMove get move => widget.move;
  MoveState? _picked;

  static const _shown = [MoveState.ready, MoveState.check, MoveState.missing, MoveState.failed, MoveState.best, MoveState.moved];

  static String _label(MoveState s) => switch (s) {
        MoveState.ready => tr('Ready'),
        MoveState.best => tr('Nothing better found'),
        MoveState.check => tr('To check'),
        MoveState.missing => tr('Not found'),
        MoveState.failed => tr('No answer'),
        MoveState.moved => tr('Moved'),
        MoveState.waiting => tr('Waiting'),
      };

  Future<void> _move() async {
    final messenger = ScaffoldMessenger.of(context), m = move;
    final n = await m.move();
    if (!mounted || n == 0) return;
    showToast(messenger, plural(n, 'Moved 1 title', 'Moved {n} titles'), const Duration(seconds: 6),
        action: (tr('Undo'), () => unawaited(m.undo())));
  }

  /// Leaves the move going, unless there's nothing left to do in it.
  void _leave() {
    final m = move;
    if (!m.searching && !m.moving && !m.unfinished && m.chosen == 0 && !m.canUndo && m.group(MoveState.check).isEmpty) app.endMove();
  }

  void _drop() {
    Navigator.of(context).pop();
    app.endMove();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        onPopInvokedWithResult: (gone, _) {
          // Once the page is on its way out: it still draws the move while it goes.
          if (gone) WidgetsBinding.instance.addPostFrameCallback((_) => app.libraryMove.value == move ? _leave() : null);
        },
        child: Watch(
          on: [move.part(LibraryMove.groupsPart), move.part(LibraryMove.workPart), app.settings.part('ui.')],
          builder: (context, _) => _build(context),
        ),
      );

  Widget _build(BuildContext context) {
    final desk = isDesktop(context);
    final groups = [for (final s in _shown) if (move.group(s).isNotEmpty) s];
    final at = groups.contains(_picked) ? _picked : groups.firstOrNull;
    final keys = at == null ? const <String>[] : move.group(at);
    final ticks = at == MoveState.ready || at == MoveState.check;
    final searching = move.searching, moving = move.moving, chosen = move.chosen;
    return Pane(
      title: tr('Migrate library'),
      onBack: () => Navigator.of(context).maybePop(),
      actions: [
        MenuButton(moreIcon(context), tr('More'), () => [
              if (ticks && !moving) ...[
                MenuAct(tr('Select all'), () => move.tickAll(at!, true), icon: Icons.select_all),
                MenuAct(tr('Select none'), () => move.tickAll(at!, false), icon: Icons.deselect),
              ],
              if (move.canUndo && !moving) MenuAct(tr('Undo the move'), () => unawaited(move.undo()), icon: Icons.undo),
              MenuAct(tr('Close this list'), moving ? null : _drop, icon: Icons.close),
            ]),
      ],
      fab: chosen == 0 && !moving
          ? null
          : PaneButton(moving ? Icons.stop : Icons.drive_file_move_outlined,
              moving ? tr('Stop') : plural(chosen, 'Move 1 title', 'Move {n} titles'), moving ? move.stopMoving : () => unawaited(_move())),
      body: SectionList(
        padding: withBarRoom(context, EdgeInsets.fromLTRB(desk ? 28 : 16, desk ? 28 : 16, desk ? 28 : 16, 88)),
        maxWidth: 820,
        parts: [
          if (searching || moving || move.unfinished || move.trouble != null) _MoveCard(move),
          if (move.total == 0) EmptyState(Icons.published_with_changes, tr('Nothing to move')),
          if (groups.length > 1 || at != null && at != MoveState.ready)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                child: Row(spacing: Gaps.min, children: [
                  for (final s in groups)
                    ChoiceChip(label: Text('${_label(s)}  ${move.group(s).length}'), selected: s == at, onSelected: (_) => setState(() => _picked = s)),
                ]),
              ),
            ),
          if (at == MoveState.failed && !searching)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Align(alignment: AlignmentDirectional.centerStart, child: AppButton(Icons.refresh, tr('Try again'), () => unawaited(move.retry()), prominent: false)),
            ),
          if (at != null)
            LazySection(
              rows: keys.length,
              row: (context, i) => Watch(key: ValueKey(keys[i]), on: [move.part(keys[i]), move.part(LibraryMove.workPart), app.settings.part('ui.')], builder: (context, _) => _row(context, move.title(keys[i]))),
            ),
        ],
      ),
    );
  }

  static String _doubt(MovingTitle t, MoveDoubt d) => switch (d) {
        MoveDoubt.silent => tr("its source didn't open it"),
        // Said with the copy's figures.
        MoveDoubt.broken => '',
        MoveDoubt.names => tr('only an alternative title matches'),
        MoveDoubt.authors => tr('another author'),
        MoveDoubt.several => tr('several by that name'),
        MoveDoubt.fewer => t.gallery.isSeries ? tr('fewer chapters') : tr('fewer pages'),
        MoveDoubt.unread => plural(t.lost, '1 chapter you read is missing', '{n} chapters you read are missing'),
      };

  /// The user picks the copy: among those compared, or by hand where none was found.
  Future<void> _choose(MovingTitle t) async {
    Future<Gallery?> byHand(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<Gallery>(builder: (_) => _Choose(move, t.gallery)));
    final none = t.state == MoveState.missing || t.state == MoveState.failed || t.state == MoveState.waiting;
    final g = none
        ? await byHand(context)
        : await Navigator.of(context).push(MaterialPageRoute<Gallery>(builder: (_) => VersionsScreen(t.gallery, byHand: byHand, chosen: t.to?.key)));
    if (g == null) return;
    try {
      await move.pick(t.key, g);
    } on Stopped {
      return;
    } on Exception catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Widget _row(BuildContext context, MovingTitle t) {
    final moving = move.moving;
    final choose = IconButton(tooltip: tr('Choose another…'), icon: const Icon(Icons.manage_search), onPressed: moving ? null : () => _choose(t));
    switch (t.state) {
      case MoveState.ready || MoveState.check:
        List<MenuAct> menu() => [
              MenuAct.header(t.gallery.title),
              MenuAct(tr('Open'), () => openDetail(context, t.to!), icon: Icons.open_in_new),
              MenuAct(tr('Choose another…'), moving ? null : () => _choose(t), icon: Icons.manage_search),
            ];
        final to = t.to!, renamed = titleKey(to.title) != titleKey(t.gallery.title);
        return _MoveRow(
          t,
          notes: [
            if (renamed) (tr('as “{title}”', {'title': to.title}), false),
            for (final d in MoveDoubt.values) if (t.doubts.contains(d)) if (_doubt(t, d) case final s when s.isNotEmpty) (s, true),
          ],
          menu: menu,
          choose: choose,
          onTap: () => _choose(t),
          onTick: moving ? null : () => move.toggle(t.key),
        );
      case MoveState.moved:
        return CopyRow(gallery: t.to!, line: SourceName(t.to!.source, note: tr('Moved here')));
      case MoveState.best:
        return CopyRow(gallery: t.gallery, line: SourceName(t.gallery.source, note: t.alone ? tr('No other source has it') : ''), trailing: choose, onTap: moving ? null : () => _choose(t));
      case MoveState.missing || MoveState.failed || MoveState.waiting:
        return CopyRow(gallery: t.gallery, line: SourceName(t.gallery.source), trailing: choose, onTap: moving ? null : () => _choose(t));
    }
  }
}

/// The library's copy of a title and the one it goes to: both covers, then what changes. On a
/// narrow screen, or with large text, every row has its words under the covers.
class _MoveRow extends StatelessWidget {
  final MovingTitle title;

  /// What to know about the new copy, and whether it's a warning.
  final List<(String, bool)> notes;
  final List<MenuAct> Function() menu;
  final VoidCallback onTap;
  final VoidCallback? onTick;
  final Widget choose;
  const _MoveRow(this.title, {required this.notes, required this.menu, required this.choose, required this.onTap, required this.onTick});

  static const _coverW = 56.0, _arrow = 20.0, _covers = 2 * _coverW + _arrow + 8, _wordsW = 116.0;

  /// What the copies hold, each with whether it gets better (1), worse (-1) or neither.
  static List<(String, int)> _figures(VersionStats a, VersionStats b) {
    String change(int from, int to) => from == 0 || from == to ? '$to' : '$from → $to';
    return [
      if (b.chapters > 0)
        (tr('{n} ch', {'n': change(a.chapters, b.chapters)}), b.chapters.compareTo(a.chapters))
      else if (b.pages > 0)
        (tr('{n} p', {'n': change(a.pages, b.pages)}), b.pages.compareTo(a.pages)),
      if (a.missing > 0 && b.missing == 0) (tr('no gaps'), 1),
      for (final w in copyWarnings(b)) (w, -1),
      if (b.px > 0) ('${change(a.px, b.px)} px', a.px == 0 ? 0 : b.px.compareTo(a.px)),
    ];
  }

  Widget _cover(Widget cover) => ClipRRect(borderRadius: BorderRadius.circular(Radii.sm), child: SizedBox(width: _coverW, height: _coverW * 1.45, child: cover));

  Widget _words(BuildContext context, String name, double width) {
    final from = title.gallery, to = title.to!, s = Theme.of(context).colorScheme, help = RowText.help(context);
    final strong = help?.copyWith(color: s.onSurface, fontWeight: FontWeight.w600);
    Widget line(String text, TextStyle? style, {int lines = 2, TextSpan? span}) {
      final scaler = wordsFit(context, text, style, width);
      return span == null
          ? Text(text, maxLines: lines, overflow: TextOverflow.ellipsis, textScaler: scaler, style: style)
          : Text.rich(span, maxLines: lines, overflow: TextOverflow.ellipsis, textScaler: scaler, style: style);
    }

    final old = sourceNameOf(from.source), best = sourceNameOf(to.source);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
      line(name, RowText.title(context)),
      line('$old → $best', strong, span: TextSpan(children: [TextSpan(text: '$old → ', style: help), TextSpan(text: best)])),
      Wrap(spacing: Gaps.min, children: [
        for (final (text, change) in _figures(title.mine, title.stats))
          line(
              text,
              change == 0
                  ? help
                  : help?.copyWith(color: change > 0 ? StatusColors.ok(context) : StatusColors.warn(context), fontWeight: FontWeight.w600)),
      ]),
      for (final (text, warn) in notes) line(text, warn ? help?.copyWith(color: StatusColors.warn(context)) : help),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final from = title.gallery, to = title.to!;
    return FilteredRow(
      from,
      key: ValueKey(from.key),
      cover: GalleryCover(from, item: app.library.byKey[from.key], width: _coverW),
      onTap: onTap,
      builder: (context, cover, name, onTap) => InkWell(
        onTap: onTap,
        onLongPress: () {
          haptic();
          showActions(context, menu());
        },
        onSecondaryTapUp: (d) => showActions(context, menu(), at: d.globalPosition),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 4, 12),
          child: WidthBuilder(builder: (context, width) {
            final covers = Row(mainAxisSize: MainAxisSize.min, children: [
              _cover(cover),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Icon(Icons.arrow_forward, size: _arrow, color: Palette(context).muted)),
              FilteredRow(
                to,
                cover: GalleryCover(to, width: _coverW),
                onTap: onTap,
                builder: (context, cover, _, onTap) => ExcludeSemantics(child: GestureDetector(onTap: onTap, child: _cover(cover))),
              ),
            ]);
            final tick = Checkbox(value: title.on, semanticLabel: from.title, onChanged: onTick == null ? null : (_) => onTick!());
            final beside = width - _covers - 12 - 48;
            if (beside < MediaQuery.textScalerOf(context).scale(_wordsW)) {
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [covers, tick]),
                const SizedBox(height: 10),
                Row(children: [Expanded(child: _words(context, name, width - 48)), choose]),
              ]);
            }
            return Row(children: [covers, const SizedBox(width: 12), Expanded(child: _words(context, name, beside)), Column(mainAxisSize: MainAxisSize.min, children: [tick, choose])]);
          }),
        ),
      ),
    );
  }
}

/// Every source searched by hand for a copy of [title]; gives the one tapped.
class _Choose extends StatefulWidget {
  final LibraryMove move;
  final Gallery title;
  const _Choose(this.move, this.title);
  @override
  State<_Choose> createState() => _ChooseState();
}

class _ChooseState extends State<_Choose> {
  late final _text = TextEditingController(text: widget.title.title);
  var _stop = Stop();
  List<Gallery> _found = const [];
  bool _searching = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _stop.stop();
    _text.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    _stop.stop();
    final stop = _stop = Stop();
    setState(() {
      _found = const [];
      _error = null;
      _searching = true;
    });
    try {
      await widget.move.results(widget.title.seriesKey, _text.text.trim(), (l) {
        if (mounted && !stop.stopped) setState(() => _found = l);
      }, stop: stop);
    } on Stopped {
      return;
    } on Exception catch (e) {
      if (mounted && !stop.stopped) setState(() => _error = '$e');
    }
    if (mounted && !stop.stopped) setState(() => _searching = false);
  }

  @override
  Widget build(BuildContext context) {
    final desk = isDesktop(context), side = desk ? 28.0 : 16.0, found = _found;
    return Pane(
      title: tr('Choose a copy'),
      onBack: () => Navigator.of(context).maybePop(),
      body: Column(children: [
        Padding(
          padding: EdgeInsets.fromLTRB(side, 12, side, 4),
          child: Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: SearchBox(tr('Search'), controller: _text, width: 820, onSubmitted: (_) => _search()))),
        ),
        Expanded(
          child: _error != null
              ? EmptyState(Icons.error_outline, _error!, action: OutlinedButton(onPressed: _search, child: Text(tr('Try again'))))
              : found.isEmpty
                  ? (_searching ? const Center(child: Spinner()) : EmptyState(Icons.search_off, tr('No matches')))
                  : SectionList(maxWidth: 820, padding: withBarRoom(context, EdgeInsets.fromLTRB(side, 12, side, 24)), parts: [
                          LazySection(
                            rows: found.length,
                            row: (context, i) => CopyRow(gallery: found[i], line: SourceName(found[i].source), onTap: () => Navigator.of(context).pop(found[i])),
                          ),
                        ]),
        ),
      ]),
    );
  }
}

/// How the move goes in the library and on Migrate library: tapped, it opens.
class MoveBanner extends StatelessWidget {
  final LibraryMove move;
  const MoveBanner(this.move, {super.key});

  @override
  Widget build(BuildContext context) => _MoveCard(move, onTap: () => openLibraryMove(context));
}

class _MoveCard extends StatelessWidget {
  final LibraryMove move;
  final VoidCallback? onTap;
  const _MoveCard(this.move, {this.onTap});

  @override
  Widget build(BuildContext context) => Watch(
      on: [move.part(LibraryMove.workPart), move.part(LibraryMove.groupsPart), app.settings.part('theme.borders')],
      builder: (context, _) {
        final p = Palette(context), searching = move.searching, unfinished = move.unfinished, moving = move.moving;
        final going = searching || unfinished, chosen = move.chosen, check = move.group(MoveState.check).length, moved = move.group(MoveState.moved).length;
        final deeper = move.deeper;
        final text = going
            ? deeper != null
                ? tr('Looking for larger pages: {done} of {n}', {'done': deeper.done, 'n': deeper.of})
                : tr('Checked {done} of {n}', {'done': move.looked, 'n': move.total})
            : moving
                ? tr('Moving…')
                : chosen > 0
                    ? plural(chosen, '1 title to move', '{n} titles to move')
                    : check > 0
                        ? plural(check, '1 title to check', '{n} titles to check')
                        : moved > 0
                            ? plural(moved, 'Moved 1 title', 'Moved {n} titles')
                            : tr('Nothing to move');
        final trouble = move.trouble, more = trouble ?? (searching ? _left(move) : unfinished ? tr('Paused') : null);
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Material(
            color: p.card,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
            child: InkWell(
              onTap: onTap,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 6, 6),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(text, style: RowText.title(context)),
                          if (more != null) Text(more, style: RowText.help(context)?.copyWith(color: trouble == null ? null : StatusColors.warn(context))),
                        ]),
                      ),
                      if (searching)
                        IconButton(tooltip: tr('Pause'), icon: const Icon(Icons.pause), onPressed: move.pause)
                      else if (unfinished)
                        IconButton(tooltip: tr('Continue'), icon: const Icon(Icons.play_arrow), onPressed: () => unawaited(move.search()))
                      else if (!moving && onTap != null)
                        IconButton(tooltip: tr('Close this list'), icon: const Icon(Icons.close), onPressed: app.endMove),
                    ]),
                  ),
                ),
                if (going || moving) ProgressBar(value: moving || move.total == 0 ? null : deeper != null ? deeper.done / deeper.of : move.looked / move.total),
              ]),
            ),
          ),
        );
      });
}
