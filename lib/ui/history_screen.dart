import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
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
  bool searching = false;
  String query = '';

  // The rows with their galleries, read from the database for a version of the history; the
  // last ones stay up while newer ones are read.
  List<HistoryEntry>? _rows;
  int? _rowsOf, _reading;

  void _read() {
    final gen = app.history.generation;
    if (_rowsOf == gen || _reading == gen) return;
    _reading = gen;
    app.history.latestEntries().then((l) {
      if (!mounted || _reading != gen) return;
      setState(() {
        _rows = l;
        _rowsOf = gen;
      });
    }, onError: (Object _) {
      // Shown by the save banner when the database is the problem; the last rows stay.
      if (_reading == gen) _reading = null;
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.history, app.settings, app.library, app.bringingIn]),
        builder: (context, _) {
          final all = app.history.latest, q = query.trim().toLowerCase();
          _read();
          final read = _rows ?? const <HistoryEntry>[];
          final l = q.isEmpty ? read : read.where((e) => '${e.gallery.title} ${e.gallery.titleAlt}'.toLowerCase().contains(q)).toList();
          // Headings and rows in one flat list, for a lazy builder.
          final rows = <Object>[];
          DateTime? day;
          for (final e in l) {
            final d = DateUtils.dateOnly(e.at);
            if (d != day) rows.add(day = d);
            rows.add(e);
          }
          final desk = isDesktop(context);
          return Pane(
            title: tr('History'),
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
                  if (await confirm(context, tr('Clear history?'), tr('Reading positions and chapters marked read go too.'), ok: tr('Clear'), danger: true)) {
                    app.history.clear();
                  }
                }, iconOnly: true),
            ],
            body: all.isEmpty
                ? app.bringingIn.value
                    ? EmptyState(Icons.sync, tr('Updating your library…'))
                    : EmptyState(Icons.history, app.settings.b('priv.history') ? tr('Nothing read yet') : tr('History is off (Settings › Privacy)'))
                : _rows == null
                    ? const SizedBox()
                    : l.isEmpty
                    ? EmptyState(Icons.search_off, tr('No matches'))
                    : WidthBuilder(builder: (context, width) {
                        final pad = desk ? 24.0 : 8.0, side = ((width - 860) / 2).clamp(pad, double.infinity);
                        return ListView.builder(
                          padding: withBarRoom(context, EdgeInsets.fromLTRB(side, 8, side, 16)),
                          itemCount: rows.length,
                          itemBuilder: (context, i) => switch (rows[i]) {
                            final DateTime d => _Day(d),
                            final HistoryEntry e => _Row(e, key: ValueKey(e.gallery.seriesKey)),
                            _ => const SizedBox(),
                          },
                        );
                      }),
          );
        },
      );
}

/// "Today", "Yesterday", the weekday this past week, else the date.
String dayLabel(BuildContext context, DateTime d) {
  final today = DateUtils.dateOnly(DateTime.now()), days = today.difference(d).inDays;
  final l = MaterialLocalizations.of(context);
  if (days == 0) return tr('Today');
  if (days == 1) return tr('Yesterday');
  if (days > 1 && days < 7) return l.formatFullDate(d).split(',').first;
  return d.year == today.year ? l.formatMediumDate(d) : l.formatFullDate(d).split(', ').skip(1).join(', ');
}

class _Day extends StatelessWidget {
  final DateTime d;
  const _Day(this.d);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
        child: Text(dayLabel(context, d),
            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: Palette(context).muted)),
      );
}

class _Row extends StatelessWidget {
  final HistoryEntry e;
  const _Row(this.e, {super.key});

  @override
  Widget build(BuildContext context) {
    final read = e.gallery, chapter = read.chapter.isNotEmpty;
    final g = chapter ? read.series : read;
    final item = app.library.byKey[g.key], readItem = app.library.byKey[read.key];
    final page = read.pages > 0 ? 'p. ${e.page + 1}/${read.pages}' : 'p. ${e.page + 1}';
    final line = [if (chapter) read.chapterTitle, page, TimeOfDay.fromDateTime(e.at).format(context)].join(' · ');
    void remove() {
      final keys = app.history.hide(g.seriesKey);
      if (keys.isNotEmpty) toast(context, tr('Removed from history'), undo: () => app.history.unhide(keys));
    }

    void resume() => openReader(context, read, item: readItem);
    void menu([Offset? at]) => showGalleryMenu(context, g, at: at, item: item, extra: [
          MenuAct(chapter ? tr('Continue {chapter}', {'chapter': read.chapterTitle}) : tr('Continue'), resume, icon: Icons.play_arrow),
          MenuAct(tr('Remove from history'), remove, icon: Icons.history_toggle_off),
        ]);
    const coverW = 52.0;
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: () => openDetail(context, g, item: item),
      onLongPress: () {
        haptic();
        menu();
      },
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.sm),
            child: SizedBox(width: coverW, height: coverW * 1.45, child: GalleryCover(g, item: item, width: coverW)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(displayTitle(g), maxLines: 2, overflow: TextOverflow.ellipsis, style: RowText.title(context)),
              const SizedBox(height: 3),
              Text(line, style: RowText.help(context)),
            ]),
          ),
          // Narrow (a big app size): the title needs the room; Remove stays in the menu.
          if (MediaQuery.sizeOf(context).width >= 360)
            IconButton(tooltip: tr('Remove from history'), icon: const Icon(Icons.delete_outline), onPressed: remove),
          IconButton(tooltip: chapter ? tr('Continue {chapter}', {'chapter': read.chapterTitle}) : tr('Continue'), icon: const Icon(Icons.play_arrow), onPressed: resume),
        ]),
      ),
    );
  }
}
