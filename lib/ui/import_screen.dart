import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/library.dart';
import '../core/local_import.dart';
import '../core/local_works.dart' show readNumbers;
import '../core/work.dart';
import '../platform/pick_files.dart';
import 'kit/kit.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';

List<MenuAct> importActions(BuildContext context) => [
      MenuAct(tr('Import files…'), () => importLocal(context, folder: false), icon: Icons.note_add_outlined),
      MenuAct(tr('Import a folder…'), () => importLocal(context, folder: true), icon: Icons.create_new_folder_outlined),
    ];

/// Asks for the user's own files, then shows what's in them. An import already going shows instead.
Future<void> importLocal(BuildContext context, {required bool folder}) async {
  Future<void> open(_Picking? picking) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ImportScreen._(picking)));
  if (app.localImport.run != null) return open(null);
  final picking = _Picking(folder);
  try {
    // Nothing to show while the system's own picker is open.
    await picking.closed;
  } on Exception catch (e) {
    if (context.mounted) toast(context, '$e');
    return;
  }
  if (picking.cancelled) return;
  if (!context.mounted) return picking.drop();
  await open(picking);
}

/// What the user picks, on its way: a phone copies it first.
class _Picking {
  _Picking(bool folder) {
    final closed = Completer<void>();
    this.closed = closed.future;
    picked = pickWorks(
        folder: folder,
        inbox: () => app.localImport.inbox,
        stop: stop,
        onBytes: (n) {
          bytes.value = n;
          if (!closed.isCompleted) closed.complete();
        });
    picked.then((p) {
      cancelled = p == null;
      if (!closed.isCompleted) closed.complete();
    }, onError: (Object e) => closed.isCompleted ? null : closed.completeError(e));
  }
  late final Future<Picked?> picked;
  late final Future<void> closed;
  final stop = Stop();
  final bytes = ValueNotifier(0), files = ValueNotifier(0);
  bool cancelled = false;

  void drop() {
    stop.stop();
    unawaited(picked.then((_) {}, onError: (Object _) {}).then((_) => app.localImport.emptyInbox()));
  }
}

String _size(int bytes) => bytes < 1e6 ? '${(bytes / 1e3).ceil()} KB' : bytes < 1e9 ? '${(bytes / 1e6).round()} MB' : '${(bytes / 1e9).toStringAsFixed(1)} GB';

class ImportScreen extends StatefulWidget {
  final _Picking? _picking;
  const ImportScreen._(this._picking);

  /// The import going on, or how it went.
  const ImportScreen.running({super.key}) : _picking = null;
  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  ImportPlan? _plan;
  String? _error;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    if (widget._picking case final p?) unawaited(_look(p));
  }

  Future<void> _look(_Picking p) async {
    try {
      final picked = await p.picked;
      if (picked == null || !mounted) return;
      final plan = await app.localImport.look(picked, stop: p.stop, onFiles: (n) => p.files.value = n);
      if (mounted) setState(() => _plan = plan);
    } on Stopped {
      // The page closed.
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    if (!_started) widget._picking?.drop();
    _plan?.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    final route = ModalRoute.of(context);
    setState(() => _started = true);
    final run = await app.localImport.start(_plan!);
    if (!mounted || run.failed.isNotEmpty) return;
    if (run.imported > 0) toast(context, plural(run.imported, 'Imported 1 title', 'Imported {n} titles'));
    if (route?.isCurrent ?? false) Navigator.of(context).pop();
  }

  Future<void> _rename(PlannedWork w) async {
    final t = await promptText(context, tr('Title'), initial: w.title, ok: tr('Rename'));
    if (t != null && t.trim().isNotEmpty) _plan!.rename(w, t);
  }

  Future<void> _join(List<PlannedWork> list) async {
    final shared = readNumbers([for (final w in list) w.title])?.stem ?? '';
    final t = await promptText(context, tr('Series title'), initial: shared.isEmpty ? list.first.title : shared, ok: tr('Create'));
    if (t != null && t.trim().isNotEmpty) _plan!.join(list, t);
  }

  Future<void> _categories() async {
    final ids = await pickCategories(context, initial: _plan!.categories, title: tr('Categories'));
    if (ids != null) _plan!.put(ids);
  }

  Future<void> _into(BuildContext anchor, PlannedWork w) => showActions(anchor, [
        MenuAct.header(tr('Add its chapters to')),
        MenuAct(tr('A new series'), () => _plan!.putInto(w, null), checked: w.into == null),
        for (final LibraryItem s in _plan!.seriesFor(w)) MenuAct(s.gallery.title, () => _plan!.putInto(w, s), checked: w.into == s.gallery.key),
      ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_plan, app.localImport]),
        builder: (context, _) {
          if (_started || widget._picking == null) return Pane(title: tr('Import'), body: _Running(app.localImport.run));
          final plan = _plan;
          if (_error case final e?) return Pane(title: tr('Import'), body: EmptyState(Icons.error_outline, e));
          if (plan == null) return Pane(title: tr('Import'), body: _Gathering(widget._picking!));
          final chosen = plan.chosen.toList();
          final joined = [for (final w in chosen) if (ImportPlan.joins(w)) w];
          return Pane(
            title: tr('Import'),
            subtitle: chosen.isEmpty ? null : _size(chosen.fold(0, (n, w) => n + w.bytes)),
            actions: [if (joined.length > 1) BarAction(Icons.library_books_outlined, tr('Make one series…'), () => _join(joined))],
            fab: plan.works.isEmpty ? null : PaneButton(Icons.download_done, plural(chosen.length, 'Import 1 title', 'Import {n} titles'), chosen.isEmpty ? null : _import),
            body: _list(context, plan),
          );
        },
      );

  Widget _list(BuildContext context, ImportPlan plan) {
    final works = plan.works, refused = plan.refused;
    if (works.isEmpty && refused.isEmpty) return EmptyState(Icons.search_off, tr('No comics found'));
    final side = isDesktop(context) ? 24.0 : 16.0;
    final names = [for (final c in app.shelf.categories) if (plan.categories.contains(c.id)) c.name];
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: withBarRoom(context, EdgeInsets.fromLTRB(side, 16, side, 88)),
        sliver: SliverMainAxisGroup(slivers: [
          if (works.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Section(children: [
                FieldRow(
                    title: tr('Categories'),
                    small: true,
                    onTap: _categories,
                    control: Row(mainAxisSize: MainAxisSize.min, children: [
                      ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180),
                          child: Text(names.isEmpty ? tr('None') : names.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Palette(context).muted))),
                      const SizedBox(width: 4),
                      choiceArrow(context),
                    ])),
              ]),
            ),
            SliverList.builder(
              itemCount: works.length,
              itemBuilder: (_, i) => SectionRow(first: i == 0, last: i == works.length - 1, child: _row(plan, works[i])),
            ),
          ],
          if (refused.isNotEmpty) ...[
            SliverToBoxAdapter(child: Padding(padding: EdgeInsets.only(top: works.isEmpty ? 0 : 24), child: SectionTitle(tr("Can't be imported")))),
            SliverList.builder(
              itemCount: refused.length,
              itemBuilder: (_, i) => SectionRow(first: i == 0, last: i == refused.length - 1, child: ListTile(title: Text(refused[i].name), subtitle: Text(refused[i].why))),
            ),
          ],
        ]),
      ),
    ]);
  }

  String _about(ImportPlan plan, PlannedWork w) {
    final n = w.left == null ? w.count - w.there : w.count;
    if (w.nothingNew) return tr('Already in the library');
    if (!w.work.series) return plural(w.work.parts.single.pages, '1 page', '{n} pages');
    if (plan.seriesOf(w) case final s? when w.left == null) return plural(n, '1 new chapter for “{title}”', '{n} new chapters for “{title}”', {'title': s.gallery.title});
    return plural(n, '1 chapter', '{n} chapters');
  }

  Widget _row(ImportPlan plan, PlannedWork w) => Row(children: [
        Expanded(
          child: CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: const EdgeInsetsDirectional.only(start: 8),
            value: w.on,
            title: Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(_about(plan, w)),
            onChanged: w.nothingNew ? null : (_) => plan.toggle(w),
          ),
        ),
        Builder(
          builder: (c) => IconButton(
            tooltip: tr('More'),
            icon: Icon(moreIcon(c)),
            onPressed: () => showActions(c, [
              MenuAct.header(w.title),
              MenuAct(tr('Rename…'), w.into != null || w.work.hon != null || w.work.parts.first.hon != null ? null : () => _rename(w), icon: Icons.edit_outlined),
              if (plan.joinsSeries(w)) MenuAct(tr('Add to a series…'), () => _into(c, w), icon: Icons.playlist_add),
              if (w.work.series && w.work.hon == null && w.count > 1) MenuAct(tr('Import as separate titles'), () => plan.split(w), icon: Icons.call_split),
            ]),
          ),
        ),
        const SizedBox(width: 4),
      ]);
}

/// The files on their way from a phone's storage, then being looked through.
class _Gathering extends StatelessWidget {
  final _Picking picking;
  const _Gathering(this.picking);

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Spinner(),
          const SizedBox(height: 16),
          ListenableBuilder(
              listenable: Listenable.merge([picking.bytes, picking.files]),
              builder: (_, _) => Text(switch ((picking.files.value, picking.bytes.value)) {
                    (0, 0) => tr('Reading the files…'),
                    (0, final n) => tr('Reading the files… {size}', {'size': _size(n)}),
                    (final n, _) => plural(n, 'Looked through 1 file…', 'Looked through {n} files…'),
                  })),
        ]),
      );
}

class _Running extends StatelessWidget {
  final ImportRun? run;
  const _Running(this.run);

  @override
  Widget build(BuildContext context) {
    final r = run, text = Theme.of(context).textTheme, p = Palette(context);
    if (r == null) return const SizedBox.shrink();
    return ListView(padding: withBarRoom(context, const EdgeInsets.all(24)), children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!r.over) ...[
              Text(r.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium),
              const SizedBox(height: 12),
              ProgressBar(value: r.progress),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: Text(tr('{done} of {total}', {'done': r.done, 'total': r.total}), style: text.bodyMedium?.copyWith(color: p.muted))),
                AppButton(null, tr('Stop'), r.stop.stopped ? null : r.stop.stop, prominent: false),
              ]),
            ] else if (r.imported > 0)
              Text(plural(r.imported, 'Imported 1 title', 'Imported {n} titles'), style: text.titleMedium),
            if (r.failed.isNotEmpty) ...[
              if (!r.over || r.imported > 0) const SizedBox(height: 24),
              Section(title: tr("Couldn't be imported"), children: [for (final f in r.failed) ListTile(title: Text(f.name), subtitle: Text(f.why))]),
            ],
            if (r.over)
              AppButton(null, tr('Done'), () {
                Navigator.of(context).pop();
                app.localImport.dismiss();
              }),
          ]),
        ),
      ),
    ]);
  }
}

/// Over the library while an import goes on, and after one that left something out.
class ImportBanner extends StatelessWidget {
  const ImportBanner({super.key});

  @override
  Widget build(BuildContext context) => Watch(
      on: [app.localImport, app.settings.part('theme.borders')],
      builder: (context, _) {
        final r = app.localImport.run, p = Palette(context);
        if (r == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: p.card,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
            child: InkWell(
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ImportScreen.running())),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                      r.over
                          ? plural(r.failed.length, "1 title couldn't be imported", "{n} titles couldn't be imported")
                          : tr('Importing {done} of {total}', {'done': r.done + 1 > r.total ? r.total : r.done + 1, 'total': r.total}),
                      style: Theme.of(context).textTheme.bodyMedium),
                  if (!r.over) ...[const SizedBox(height: 10), ProgressBar(value: r.progress)],
                ]),
              ),
            ),
          ),
        );
      });
}
