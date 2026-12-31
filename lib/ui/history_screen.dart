import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/models.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import 'beside.dart';
import 'chapters.dart' show spotLabel;
import 'day_table.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';

/// What was read, newest first, under a heading per day: one row per series, at the chapter
/// read last. A row opens the series; its play button carries on reading.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _icon = GlobalKey(), _focus = FocusNode(), _text = TextEditingController();
  final _pick = Pick(), _selection = Selection();
  bool searching = false;
  String query = '';

  // The rows read so far with their galleries, a page at a time as the list reaches its end, for
  // a version of the history and a search; the last ones stay up while newer ones are read.
  List<HistoryEntry>? _rows;
  // Where in the history's list the next page starts; null at its end.
  int? _next;
  (int, String)? _rowsOf, _reading;
  bool _more = false;

  static const _page = 50;

  void _read() {
    final at = (app.history.generation, query.trim().toLowerCase());
    if (_rowsOf == at || _reading == at) return;
    _reading = at;
    // As many as are up, so the list doesn't shrink under the finger when something is read.
    final count = (_rowsOf?.$2 == at.$2 ? _rows?.length ?? 0 : 0).clamp(_page, 1 << 30);
    app.history.latestEntries(count: count, query: at.$2).then((r) {
      if (!mounted || _reading != at) return;
      setState(() {
        _rows = r.$1;
        _next = r.$2;
        _rowsOf = at;
        _more = false;
      });
    }, onError: (Object _) {
      // Shown by the save banner when the database is the problem; the last rows stay.
      if (_reading == at) _reading = null;
    });
  }

  void _readMore() {
    final at = _rowsOf, from = _next;
    if (_more || at == null || from == null || _reading != at) return;
    _more = true;
    app.history.latestEntries(from: from, count: _page, query: at.$2).then((r) {
      if (!mounted || _rowsOf != at || !_more) return;
      setState(() {
        _rows = [...?_rows, ...r.$1];
        _next = r.$2;
        _more = false;
      });
    }, onError: (Object _) {
      if (_rowsOf == at) _more = false;
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    _pick.dispose();
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.history, app.settings, app.library, app.bringingIn]),
        builder: (context, _) {
          final all = app.history.latest;
          _read();
          final l = [for (final e in _rows ?? const <HistoryEntry>[]) if (app.settings.verdict(_titleOf(e), 'history').action != BlAction.hide) e];
          final read = [for (final e in l) _Read(e)], rows = byDay(read, (r) => r.e.at);
          final desk = isDesktop(context);
          return DayBeside(
            where: 'history',
            pick: _pick,
            selection: _selection,
            rows: [for (final r in read) r.row(context)],
            columns: _Read.columns,
            more: _next == null ? null : _More(_readMore),
            actions: (context, picked) => [
              BarAction(Icons.history_toggle_off, tr('Remove'), () {
                _selection.clear();
                _remove(context, [for (final r in picked) r.gallery.seriesKey]);
              }),
            ],
            page: (context, table) => Pane(
            clear: table != null,
            title: tr('History'),
            subtitle: app.settings.private ? tr('Private reading is on') : null,
            search: !searching
                ? null
                : BarSearch(tr('Search history'),
                    controller: _text,
                    focus: _focus,
                    from: _icon,
                    onChanged: (v) => setState(() => query = v),
                    onClosed: () => setState(() {
                          searching = false;
                          query = '';
                        })),
            actions: [
              if (all.isNotEmpty) KeyedSubtree(key: _icon, child: BarAction(Icons.search, tr('Search history'), () => setState(() => searching = true), iconOnly: true)),
              if (all.isNotEmpty)
                BarAction(Icons.delete_sweep_outlined, tr('Clear history…'), () async {
                  if (await confirm(context, tr('Clear history?'), app.sync.linked ? tr('Reading positions and chapters marked read go too, on every linked device.') : tr('Reading positions and chapters marked read go too.'), ok: tr('Clear'), danger: true)) {
                    app.history.clear();
                  }
                }, iconOnly: true),
              IconButton(
                tooltip: tr('Private reading'),
                isSelected: app.settings.private,
                icon: Icon(Icons.visibility_outlined, size: desk ? 20 : 23),
                selectedIcon: Icon(Icons.visibility_off, size: desk ? 20 : 23, color: Palette(context).s.primary),
                onPressed: () {
                  final on = app.settings.private = !app.settings.private;
                  toast(context, on ? tr('Private reading is on until Hon closes') : tr('Private reading is off'));
                },
              ),
            ],
            body: all.isEmpty
                ? app.bringingIn.value
                    ? EmptyState(Icons.sync, tr('Updating your library…'))
                    : EmptyState(Icons.history, app.settings.b('priv.history') ? tr('Nothing read yet') : tr('History is off (Settings › Privacy)'))
                : _rows == null
                    ? const SizedBox()
                    : l.isEmpty && _next == null
                    ? EmptyState(Icons.search_off, _rows!.isEmpty ? tr('No matches') : tr('Only titles your filters hide'))
                    : table ?? WidthBuilder(builder: (context, width) {
                        final pad = desk ? 24.0 : 8.0, side = ((width - 860) / 2).clamp(pad, double.infinity);
                        return ListView.builder(
                          padding: withBarRoom(context, EdgeInsets.fromLTRB(side, 8, side, 16)),
                          itemCount: rows.length + (_next == null ? 0 : 1),
                          itemBuilder: (context, i) => switch (i < rows.length ? rows[i] : null) {
                            final DateTime d => DayHeading(d),
                            final _Read r => _Row(r, key: ValueKey(r.e.gallery.seriesKey)),
                            null => _More(_readMore),
                            _ => const SizedBox(),
                          },
                        );
                      }),
          ),
          );
        },
      );
}

/// What [e]'s row is of: the series of a chapter, else the gallery read.
Gallery _titleOf(HistoryEntry e) => e.gallery.chapter.isNotEmpty ? e.gallery.series : e.gallery;

/// The end of what's read so far: reaching it reads the next page.
class _More extends StatefulWidget {
  final VoidCallback more;
  const _More(this.more);
  @override
  State<_More> createState() => _MoreState();
}

class _MoreState extends State<_More> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.more();
    });
  }

  @override
  void didUpdateWidget(_More old) {
    super.didUpdateWidget(old);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.more();
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 64);
}

Future<void> _remove(BuildContext context, List<String> series) async {
  final gone = {for (final s in series) s: await app.history.hide(s)}..removeWhere((_, chapters) => chapters.isEmpty);
  if (gone.isEmpty || !context.mounted) return;
  toast(context, tr('Removed from history'), undo: () => gone.forEach(app.history.unhide));
}

/// A title read, and where.
class _Read {
  _Read(this.e);
  final HistoryEntry e;
  late final Gallery g = _titleOf(e);

  Gallery get read => e.gallery;
  bool get chapter => read.chapter.isNotEmpty;
  LibraryItem? get _item => app.library.byKey[g.key];
  LibraryItem? get _readItem => app.library.byKey[read.key];

  void resume(BuildContext context) => openReader(context, read, item: _readItem);
  void details(BuildContext context) => openDetail(context, g, item: _item);
  void remove(BuildContext context) => _remove(context, [g.seriesKey]);

  void menu(BuildContext context, [Offset? at]) => showGalleryMenu(context, g, at: at, item: _item, extra: [
        MenuAct(chapter ? tr('Continue {chapter}', {'chapter': read.chapterTitle}) : tr('Continue'), () => resume(context), icon: Icons.play_arrow),
        MenuAct(tr('Remove from history'), () => remove(context), icon: Icons.history_toggle_off),
      ]);

  static List<ListColumn> get columns => [
        const ListColumn('', width: ListColumns.thumb),
        ListColumn(tr('Title')),
        ListColumn(tr('Where you stopped'), width: 230),
        ListColumn(tr('Progress'), width: 72, from: 580),
        ListColumn(tr('Read', const {}, 'when'), width: 72, from: 660),
      ];

  DayRow row(BuildContext page) => DayRow(
        key: g.seriesKey,
        gallery: g,
        at: e.at,
        onOpen: () => canRead(read, _readItem) ? resume(page) : null,
        onMenu: menu,
        cells: (context, cover, name) {
          final style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: Palette(context).muted);
          return [
            ListColumns.cover(cover, height: ListColumns.height(context) - 4),
            ListColumns.cell(name, style?.copyWith(fontWeight: FontWeight.w600)),
            ListColumns.cell(spotLabel(chapter ? read.chapterTitle : '', e.page, read.pages), muted),
            read.pages > 1
                ? ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: ProgressBar(value: ((e.page + 1) / read.pages).clamp(0.0, 1.0), height: 4))
                : null,
            ListColumns.cell(TimeOfDay.fromDateTime(e.at).format(context), muted),
          ];
        },
        main: (context) => PickedHead.button(Icons.play_arrow_rounded,
            chapter ? '${tr('Continue')}: ${read.chapterTitle}' : tr('Continue, page {page}', {'page': e.page + 1}), canRead(read, _readItem) ? () => resume(context) : null),
        buttons: (context) => [(tr('Remove'), () => remove(context)), (tr('Details'), () => details(context))],
      );
}

class _Row extends StatelessWidget {
  final _Read r;
  const _Row(this.r, {super.key});

  @override
  Widget build(BuildContext context) {
    final e = r.e, read = r.read, chapter = r.chapter, g = r.g;
    final page = read.pages > 1 ? 'p. ${e.page + 1}/${read.pages}' : 'p. ${e.page + 1}';
    final line = [if (chapter) read.chapterTitle, page, TimeOfDay.fromDateTime(e.at).format(context)].join(' · ');
    const coverW = 52.0;
    return FilteredRow(
      g,
      where: 'history',
      cover: GalleryCover(g, item: r._item, width: coverW),
      onTap: () => r.details(context),
      builder: (context, cover, title, onTap) => InkWell(
        borderRadius: BorderRadius.circular(Radii.md),
        onTap: onTap,
        onLongPress: () {
          haptic();
          r.menu(context);
        },
        onSecondaryTapUp: (d) => r.menu(context, d.globalPosition),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(Radii.sm),
              child: SizedBox(width: coverW, height: coverW * 1.45, child: cover),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                TitleText(title, maxLines: 2, style: RowText.title(context)),
                const SizedBox(height: 3),
                Text(line, style: RowText.help(context)),
              ]),
            ),
            // Narrow (a big app size): the title needs the room; Remove stays in the menu.
            if (MediaQuery.sizeOf(context).width >= 360)
              IconButton(tooltip: tr('Remove from history'), icon: const Icon(Icons.delete_outline), onPressed: () => r.remove(context)),
            IconButton(tooltip: chapter ? tr('Continue {chapter}', {'chapter': read.chapterTitle}) : tr('Continue'), icon: const Icon(Icons.play_arrow), onPressed: () => r.resume(context)),
          ]),
        ),
      ),
    );
  }
}
