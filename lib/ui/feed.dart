import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/models.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'picked_title.dart' show PickList;
import 'shelf_ui.dart';
import 'navigation.dart';


/// When [e] is a browser check that failed out of sight and wants a person.
String? checkSourceOf(Object? e) => e is SourceException && e.needsCheck ? e.source : null;

/// [retry] then shows the check on screen.
Widget openCheckButton(String id, VoidCallback retry) => FilledButton.icon(
      icon: const Icon(Icons.verified_user_outlined, size: 18),
      label: Text(tr('Open the check')),
      onPressed: () {
        app.extensions.showNextCheck(id);
        retry();
      },
    );

/// What can be done with several results at once.
List<Widget> foundActions(BuildContext context, List<Gallery> picked, Selection selection) => [
      BarAction(Icons.download, tr('Download'), () {
        queueDownloads(context, picked);
        selection.clear();
      }),
      BarAction(Icons.bookmark_add_outlined, tr('Add to library'), () async {
        await addToLibrary(context, picked);
        selection.clear();
      }),
      BarAction(Icons.visibility_off_outlined, tr('Hide'), () {
        hideGalleries(context, picked);
        selection.clear();
      }),
    ];

/// Infinite list, filtered locally.
class Feed extends StatefulWidget {
  /// Given up through [Stop] once the feed is refreshed or closed.
  final Future<ResultPage> Function(String? cursor, Stop stop) load;
  final String where;
  final ValueChanged<int?>? onTotal;
  final Widget? header; // above the results, scrolling with them (see PaneHeader)
  const Feed(this.load, {super.key, this.where = 'browse', this.onTotal, this.header});
  @override
  State<Feed> createState() => _FeedState();
}

class _FeedState extends State<Feed> with AutomaticKeepAliveClientMixin {
  final items = <Gallery>[];
  final seen = <String>{};
  final scroll = ScrollController();
  final selection = Selection();
  String? cursor, error;
  Object? failure; // what [error] says
  bool loading = false, end = false, showHidden = false;
  int idle = 0; // pages in a row that added nothing visible
  int gen = 0;
  Stop _stop = Stop();
  int burst = 0; // automatic loads since the user last scrolled
  double lastPx = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    scroll.addListener(_maybe);
    nav.refreshSignal.addListener(_onRefresh);
    _load();
  }

  @override
  void dispose() {
    _stop.stop();
    nav.refreshSignal.removeListener(_onRefresh);
    scroll.dispose();
    selection.dispose();
    super.dispose();
  }

  void _onRefresh() {
    if (TickerMode.valuesOf(context).enabled && (ModalRoute.of(context)?.isCurrent ?? true)) _refresh();
  }

  void _maybe() {
    if (!scroll.hasClients) return;
    if (scroll.offset != lastPx) {
      lastPx = scroll.offset;
      burst = 0;
    }
    if (scroll.position.extentAfter >= 1200 || burst >= app.settings.i('net.autoPages') || loading) return;
    burst++;
    _load();
  }

  bool _hidden(Gallery g) {
    final s = app.settings;
    if (widget.where == 'browse' && s.b('grid.hideSaved') && app.library.byKey.containsKey(g.key)) return true;
    return s.verdict(g, widget.where).action == BlAction.hide;
  }

  Future<void> _load({bool manual = false}) async {
    if (loading || end || (error != null && !manual) || (idle >= 4 && !manual)) return;
    final my = gen;
    setState(() {
      loading = true;
      error = failure = null;
      if (manual) idle = burst = 0;
    });
    try {
      final r = await widget.load(cursor, _stop);
      if (!mounted || my != gen) return;
      final fresh = [for (final g in r.items) if (seen.add(g.key)) g];
      setState(() {
        items.addAll(fresh);
        cursor = r.next;
        end = r.next == null;
        idle = fresh.every(_hidden) ? idle + 1 : 0;
        loading = false;
      });
      if (r.total != null) widget.onTotal?.call(r.total);
      // Keep loading while the viewport isn't full (heavy blacklists).
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _maybe() : null);
    } catch (e) {
      if (!mounted || my != gen || e is Stopped) return;
      setState(() {
        loading = false;
        error = '$e';
        failure = e;
      });
    }
  }

  Future<void> _refresh() {
    gen++;
    _stop.stop();
    _stop = Stop();
    setState(() {
      items.clear();
      seen.clear();
      selection.clear();
      cursor = error = failure = null;
      end = loading = false;
      idle = burst = 0;
    });
    return _load();
  }

  List<Gallery> get _picked => [for (final g in items) if (selection.keys.contains(g.key)) g];

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SelectionScope(
      selection: selection,
      actions: (context) => foundActions(context, _picked, selection),
      child: ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.library, selection]),
        builder: (context, _) {
          final visible = showHidden ? items : [for (final g in items) if (!_hidden(g)) g];
          selection.order = [for (final g in visible) g.key];
          final hidden = items.length - visible.length, pick = PickList.of(context);
          if (visible.firstOrNull case final g?) pick?.offer(g.key, g);
          final p = Palette(context);
          final footer = Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(children: [
              if (hidden > 0 && app.settings.b('bl.showCount') || showHidden)
                TextButton(
                  onPressed: () => setState(() => showHidden = !showHidden),
                  child: Text(showHidden ? tr('Hide filtered again') : tr('{n} hidden by your settings · Show', {'n': hidden})),
                ),
              if (loading && items.isNotEmpty) const Padding(padding: EdgeInsets.all(12), child: _Waiting()),
              if (error != null && items.isNotEmpty) ...[
                Text(error!, textAlign: TextAlign.center, style: TextStyle(color: p.s.error)),
                const SizedBox(height: 8),
                if (checkSourceOf(failure) case final id?)
                  openCheckButton(id, () => _load(manual: true))
                else
                  FilledButton.tonal(onPressed: () => _load(manual: true), child: Text(tr('Retry'))),
              ] else if (!loading && !end && items.isNotEmpty)
                OutlinedButton(onPressed: () => _load(manual: true), child: Text(tr('Load more')))
              else if (end && items.isNotEmpty)
                Text(tr('End of results'), style: TextStyle(color: p.muted)),
            ]),
          );
          if (items.isEmpty) {
            final state = Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: loading
                    ? const _Waiting()
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(error == null ? Icons.search_off : Icons.cloud_off, size: 44, color: p.s.outline),
                        const SizedBox(height: 12),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 480),
                          child: SelectableText(error ?? tr('Nothing found'), textAlign: TextAlign.center),
                        ),
                        const SizedBox(height: 16),
                        if (checkSourceOf(failure) case final id?) ...[
                          openCheckButton(id, _refresh),
                          const SizedBox(height: 8),
                          TextButton(onPressed: _refresh, child: Text(tr('Try again'))),
                        ] else
                          FilledButton.tonal(onPressed: _refresh, child: Text(tr('Try again'))),
                      ]),
              ),
            );
            final header = widget.header;
            return header == null ? state : Column(children: [header, Expanded(child: state)]);
          }
          return RefreshIndicator(
            onRefresh: _refresh,
            child: GalleryGrid(
              visible.length,
              (i) => GalleryCard(visible[i],
                  key: ValueKey(visible[i].key), where: showHidden ? 'none' : widget.where, selection: selection, pick: pick),
              footer: footer,
              controller: scroll,
              header: widget.header,
            ),
          );
        },
      ),
    );
  }
}

/// Plus how long [source]'s rate limit is holding things up, when it is.
class WaitingText extends StatelessWidget {
  final String text;
  final Source source;
  const WaitingText(this.text, this.source, {super.key});
  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
        stream: Stream.periodic(const Duration(seconds: 1)),
        builder: (context, _) {
          final s = source.waiting.inSeconds;
          return Text(s < 2 ? text : '$text ${tr("Waiting for {site}'s request limit, about {s} s.", {'site': source.name, 's': s})}');
        },
      );
}

/// Says so when a rate limit is what we're waiting on.
class _Waiting extends StatelessWidget {
  const _Waiting();
  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        const Spinner(),
        StreamBuilder<void>(
          stream: Stream.periodic(const Duration(seconds: 1)),
          builder: (context, _) {
            final s = app.waiting.inSeconds;
            return Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(s < 2 ? '' : tr("Waiting for the site's request limit, about {s} s", {'s': s}),
                  style: TextStyle(color: Palette(context).muted)),
            );
          },
        ),
      ]);
}
