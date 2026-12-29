import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/folder_search.dart';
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
  _Picking(this.folder) {
    final closed = Completer<void>();
    this.closed = closed.future;
    picked = pickWorks(
        folder: folder,
        inbox: () => app.localImport.inbox,
        stop: stop,
        onPlace: (at) => place = at,
        onBytes: (n) {
          bytes.value = n;
          if (!closed.isCompleted) closed.complete();
        });
    picked.then((p) {
      cancelled = p == null;
      if (!closed.isCompleted) closed.complete();
    }, onError: (Object e) => closed.isCompleted ? null : closed.completeError(e));
  }
  final bool folder;
  late final Future<Picked?> picked;
  late final Future<void> closed;
  final stop = Stop();
  final bytes = ValueNotifier(0), files = ValueNotifier(0);
  bool cancelled = false;

  /// Where a picked folder is, when it could be read there.
  String? place;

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

  Picked? _picked;
  Stop? _looking;

  /// Its titles read where they are, instead of copied: null while they're to be copied.
  FolderSearch? _search;
  List<String> _putIn = [];

  @override
  void initState() {
    super.initState();
    if (widget._picking case final p?) unawaited(_look(p));
  }

  Future<void> _look(_Picking p) async {
    try {
      final picked = await p.picked;
      if (picked == null || !mounted || _picked != null) return;
      setState(() => _picked = picked);
      await _lookToCopy();
    } on Stopped {
      // The page closed, or the copies aren't needed.
    } on Exception catch (e) {
      if (mounted && _picked == null) setState(() => _error = '$e');
    }
  }

  Future<void> _lookToCopy() async {
    final stop = _looking = Stop();
    widget._picking!.files.value = 0;
    try {
      final plan = await app.localImport.look(_picked!, stop: stop, onFiles: (n) => stop.stopped ? null : widget._picking!.files.value = n);
      if (stop.stopped || !mounted) return plan.dispose();
      setState(() => _plan = plan);
    } on Stopped {
      // The page closed, or the files are to stay where they are.
    } on Exception catch (e) {
      if (mounted && !stop.stopped) setState(() => _error = '$e');
    }
  }

  bool get _canStay => widget._picking!.place != null && app.linked.available;

  Future<void> _stay(bool stay) async {
    if (stay == (_search != null)) return;
    final place = widget._picking!.place!, chosen = _plan?.categories;
    if (stay) {
      final may = await app.folder.askToOpen(place), there = may && await Directory(place).exists();
      if (!mounted || _search != null) return;
      if (!may) return toast(context, tr('Without access to files, Hon can only copy them.'));
      if (!there) return toast(context, '${const UnusableFolder()}');
      if (_picked?.paths.single != place) _dropCopies(place);
    }
    setState(() {
      if (stay) {
        // Two searches at once would keep a hard drive jumping between them.
        if (_plan == null) _looking?.stop();
        _search = FolderSearch(app.linked, app.shelf, app.library, place);
        _putIn = chosen ?? app.linked.at(place)?.categories ?? [];
      } else {
        _search!.dispose();
        _search = null;
        if (_plan == null && _error == null) unawaited(_lookToCopy());
        _plan?.put(_putIn);
      }
    });
  }

  /// What a phone copied of the folder, or still copies, isn't needed: from now on it's read in place.
  void _dropCopies(String place) {
    widget._picking!
      ..drop()
      ..bytes.value = 0;
    _looking?.stop();
    _plan?.dispose();
    _plan = null;
    _error = null;
    _picked = (paths: [place], skipped: const []);
  }

  Future<void> _add() async {
    final n = await _search!.add(_putIn);
    if (!mounted) return;
    toast(context, plural(n, 'Added 1 title', 'Added {n} titles'));
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _looking?.stop();
    _search?.dispose();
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
    final ids = await pickCategories(context, initial: _chosen, title: tr('Categories'));
    if (ids == null || !mounted) return;
    _search == null ? _plan!.put(ids) : setState(() => _putIn = ids);
  }

  List<String> get _chosen => _search != null ? _putIn : _plan?.categories ?? const [];

  Future<void> _into(BuildContext anchor, PlannedWork w) => showActions(anchor, [
        MenuAct.header(tr('Add its chapters to')),
        MenuAct(tr('A new series'), () => _plan!.putInto(w, null), checked: w.into == null),
        for (final LibraryItem s in _plan!.seriesFor(w)) MenuAct(s.gallery.title, () => _plan!.putInto(w, s), checked: w.into == s.gallery.key),
      ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_plan, _search, app.localImport]),
        builder: (context, _) {
          if (_started || widget._picking == null) return Pane(title: tr('Import'), body: _Running(app.localImport.run));
          if (_search case final search?) return _inPlace(context, search);
          final plan = _plan;
          if (_error case final e?) return Pane(title: tr('Import'), body: _under(context, EmptyState(Icons.error_outline, e)));
          if (plan == null) return Pane(title: tr('Import'), body: _under(context, _Gathering(widget._picking!)));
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
    if (works.isEmpty && refused.isEmpty) return _under(context, EmptyState(Icons.search_off, tr('No comics found')));
    return _titles(context, works.length, (i) => _row(plan, works[i]), refused);
  }

  static double _side(BuildContext context) => isDesktop(context) ? 24 : 16;

  Widget _choices(BuildContext context, {bool categories = true}) {
    final names = [for (final c in app.shelf.categories) if (_chosen.contains(c.id)) c.name];
    return Section(children: [
      if (_canStay)
        Builder(
          builder: (c) => _choice(c, tr('Files'), _search == null ? tr('Copy to the library') : tr('Leave where they are'), () => showActions(c, [
                MenuAct(tr('Copy to the library'), () => _stay(false), checked: _search == null),
                MenuAct(tr('Leave where they are'), () => _stay(true), checked: _search != null),
              ])),
        ),
      if (categories) _choice(context, tr('Categories'), names.isEmpty ? tr('None') : names.join(', '), _categories),
    ]);
  }

  Widget _choice(BuildContext context, String title, String value, VoidCallback onTap) => FieldRow(
      title: title,
      small: true,
      onTap: onTap,
      control: Row(mainAxisSize: MainAxisSize.min, children: [
        ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Palette(context).muted))),
        const SizedBox(width: 4),
        choiceArrow(context),
      ]));

  /// [body] while there's no list, under what can be chosen already.
  Widget _under(BuildContext context, Widget body) => !_canStay
      ? body
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: EdgeInsets.fromLTRB(_side(context), 16, _side(context), 0), child: _choices(context, categories: false)),
          Expanded(child: body),
        ]);

  Widget _inPlace(BuildContext context, FolderSearch search) {
    final titles = search.titles, n = search.chosen.length;
    final looked = plural(search.files, 'Looked through 1 file…', 'Looked through {n} files…');
    return Pane(
      title: tr('Import'),
      subtitle: search.over || titles.isEmpty ? null : looked,
      fab: titles.isEmpty ? null : PaneButton(Icons.add, plural(n, 'Add 1 title', 'Add {n} titles'), n == 0 ? null : _add),
      body: titles.isEmpty && (search.refused.isEmpty || !search.over || search.error != null)
          ? _under(
              context,
              search.error != null
                  ? EmptyState(Icons.error_outline, search.error!)
                  : search.over
                      ? EmptyState(Icons.search_off, tr('No comics found'))
                      : _Waiting(search.files == 0 ? tr('Reading the files…') : looked))
          : _titles(context, titles.length, (i) => _found(search, titles[i]), [if (search.error case final e?) (name: search.path, why: e), ...search.refused]),
    );
  }

  Widget _found(FolderSearch search, FoundTitle t) => _title(
        title: t.title,
        about: search.has(t)
            ? tr('Already in the library')
            : t.work.series ? plural(t.work.parts.length, '1 chapter', '{n} chapters') : plural(t.work.parts.single.pages, '1 page', '{n} pages'),
        on: t.on,
        onTap: t.there ? null : () => search.toggle(t),
        menu: (_) => [
          MenuAct(tr('Rename…'), t.there || t.work.hon != null || t.work.parts.first.hon != null ? null : () async {
            final name = await promptText(context, tr('Title'), initial: t.title, ok: tr('Rename'));
            if (name != null && name.trim().isNotEmpty) search.rename(t, name);
          }, icon: Icons.edit_outlined),
          if (!t.there && t.work.series && t.work.hon == null && t.work.parts.length > 1) MenuAct(tr('Import as separate titles'), () => search.split(t), icon: Icons.call_split),
        ],
      );

  Widget _titles(BuildContext context, int count, Widget Function(int i) row, List<({String name, String why})> refused) {
    final side = _side(context);
    return CustomScrollView(slivers: [
      SliverPadding(
        padding: withBarRoom(context, EdgeInsets.fromLTRB(side, 16, side, 88)),
        sliver: SliverMainAxisGroup(slivers: [
          if (count > 0) ...[
            SliverToBoxAdapter(
              child: _choices(context),
            ),
            SliverList.builder(
              itemCount: count,
              itemBuilder: (_, i) => SectionRow(first: i == 0, last: i == count - 1, child: row(i)),
            ),
          ],
          if (refused.isNotEmpty) ...[
            SliverToBoxAdapter(child: Padding(padding: EdgeInsets.only(top: count == 0 ? 0 : 24), child: SectionTitle(tr("Can't be imported")))),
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

  Widget _row(ImportPlan plan, PlannedWork w) => _title(
        title: w.title,
        about: _about(plan, w),
        on: w.on,
        onTap: w.nothingNew ? null : () => plan.toggle(w),
        menu: (c) => [
          MenuAct(tr('Rename…'), w.into != null || w.work.hon != null || w.work.parts.first.hon != null ? null : () => _rename(w), icon: Icons.edit_outlined),
          if (plan.joinsSeries(w)) MenuAct(tr('Add to a series…'), () => _into(c, w), icon: Icons.playlist_add),
          if (w.work.series && w.work.hon == null && w.count > 1) MenuAct(tr('Import as separate titles'), () => plan.split(w), icon: Icons.call_split),
        ],
      );

  Widget _title({required String title, required String about, required bool on, required VoidCallback? onTap, required List<MenuAct> Function(BuildContext) menu}) => Row(children: [
        Expanded(
          child: CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: const EdgeInsetsDirectional.only(start: 8),
            value: on,
            title: TitleText(title, maxLines: 2),
            subtitle: Text(about),
            onChanged: onTap == null ? null : (_) => onTap(),
          ),
        ),
        Builder(
          builder: (c) => IconButton(
            tooltip: tr('More'),
            icon: Icon(moreIcon(c)),
            onPressed: () => showActions(c, [MenuAct.header(title), ...menu(c)]),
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
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([picking.bytes, picking.files]),
      builder: (_, _) => _Waiting(switch ((picking.files.value, picking.bytes.value)) {
            (0, 0) => tr('Reading the files…'),
            (0, final n) => tr('Reading the files… {size}', {'size': _size(n)}),
            (final n, _) => plural(n, 'Looked through 1 file…', 'Looked through {n} files…'),
          }));
}

class _Waiting extends StatelessWidget {
  final String what;
  const _Waiting(this.what);

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [const Spinner(), const SizedBox(height: 16), Text(what)]),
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
              TitleText(r.title, maxLines: 2, style: text.titleMedium),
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
