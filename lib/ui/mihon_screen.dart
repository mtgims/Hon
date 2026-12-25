import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show Repo, RepoEntry;
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/mihon_backup.dart' show MihonBackup;
import '../core/mihon_import.dart';
import '../platform/pick_files.dart';
import 'extension_look.dart';
import 'extensions_screen.dart' show askReach;
import 'history_screen.dart' show dayLabel;
import 'kit/kit.dart';
import 'move_screen.dart' show MoveBanner;
import 'widgets.dart';

Future<void> openMihonImport(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MihonScreen()));

/// Brings a Mihon backup in: pick it, see what it holds, import, then find its titles on the
/// user's sources.
class MihonScreen extends StatefulWidget {
  const MihonScreen({super.key});
  @override
  State<MihonScreen> createState() => _MihonScreenState();
}

class _MihonScreenState extends State<MihonScreen> {
  MihonLook? _look;
  MihonResult? _result;
  MihonDone? _last;
  String? _error;
  bool _reading = false;
  final _installing = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_readLast());
  }

  Future<void> _readLast() async {
    MihonDone? last;
    try {
      last = await app.mihonImport.last();
    } on StateError {
      // hon.db can't be read: the save banner says so.
    }
    if (mounted) setState(() => _last = last);
  }

  Future<void> _pick() async {
    setState(() => _error = null);
    try {
      final file = await pickFile(maxBytes: MihonBackup.maxBytes);
      if (file == null || !mounted) return;
      setState(() => _reading = true);
      final look = await MihonImport.look(file);
      if (!mounted) return;
      setState(() => _look = look);
      if (app.extensions.listed.isEmpty) unawaited(app.extensions.updates().then((_) => mounted ? setState(() {}) : null, onError: (Object _) {}));
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _import() async {
    setState(() => _error = null);
    try {
      final r = await app.importMihon(_look!);
      if (mounted) setState(() => _result = r);
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _readLast();
  }

  Future<void> _undo() async {
    try {
      final n = await app.mihonImport.wouldUndo();
      // Its week is over.
      if (n == null) return await _readLast();
      final what = [
        n.go > 0 ? plural(n.go, '1 title leaves the library.', '{n} titles leave the library.') : tr('What was read in Mihon goes.'),
        if (n.stay > 0) plural(n.stay, '1 stays: you moved or read it since.', '{n} stay: you moved or read them since.'),
        tr('You can bring it all back in Backup and reset.'),
      ].join(' ');
      if (!mounted || !await confirm(context, tr('Undo the import?'), what, ok: n.go > 0 ? plural(n.go, 'Remove 1 title', 'Remove {n} titles') : tr('Undo'), danger: true) || !mounted) return;
      final left = await app.undoMihon();
      if (!mounted) return;
      setState(() => _result = null);
      toast(context, plural(left, '1 title left the library', '{n} titles left the library'));
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _readLast();
  }

  Future<void> _install(List<({RepoEntry entry, Repo repo})> list) async {
    setState(() => _installing.addAll([for (final x in list) x.entry.id]));
    for (final (:entry, :repo) in list) {
      try {
        if (mounted) await app.extensions.install(entry, repo, ask: askReach(context));
      } on Exception catch (e) {
        if (mounted) toast(context, '${entry.name}: $e');
      }
      if (mounted) setState(() => _installing.remove(entry.id));
    }
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([app.mihonImport, app.libraryMove, app.extensions, app.shelf, app.settings.part('priv.history'), app.settings.part('ui.')]),
      builder: (context, _) {
        final look = _look, busy = app.mihonImport.busy;
        return Pane(
          title: tr('Import from Mihon'),
          onBack: () => Navigator.of(context).maybePop(),
          fab: look == null || _result != null || busy || look.titles + look.onlyRead == 0
              ? null
              : PaneButton(Icons.download_done, look.titles == 0 ? tr('Import') : plural(look.titles, 'Import 1 title', 'Import {n} titles'), _import),
          body: busy || _reading
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Spinner(),
                  const SizedBox(height: 16),
                  Text(busy ? tr('Saving to your library…') : tr('Reading the backup…')),
                ]))
              : _list(context, look),
        );
      });

  Widget _list(BuildContext context, MihonLook? look) {
    final desk = isDesktop(context), side = desk ? 28.0 : 16.0;
    return SectionList(
      padding: withBarRoom(context, EdgeInsets.fromLTRB(side, side, side, look == null ? 28 : 88)),
      maxWidth: 820,
      parts: [
        if (_error case final e?) Section(children: [FieldRow(leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error), title: e, control: const SizedBox.shrink(), small: true)]),
        ...switch ((_result, look)) {
          (final r?, _) => _done(context, r),
          (_, final l?) => _holds(context, l),
          _ => _start(context),
        },
      ],
    );
  }

  Widget _go(BuildContext context) => Icon(Icons.chevron_right, color: Palette(context).muted);

  List<Object> _start(BuildContext context) => [
        Section(children: [
          FieldRow(
            leading: const Icon(Icons.folder_open),
            title: tr('Choose a backup…'),
            help: tr('In Mihon: Settings › Data and storage › Create backup'),
            control: _go(context),
            small: true,
            onTap: _pick,
          ),
        ]),
        if (app.libraryMove.value case final m?) MoveBanner(m),
        if ([?_find(context), if (_last case final l?) _undoRow(context, l)] case final rows when rows.isNotEmpty) Section(children: rows),
      ];

  /// For titles nothing opens yet, once no search is on.
  Widget? _find(BuildContext context) {
    final waiting = app.imported;
    if (waiting.isEmpty || app.sources.isEmpty || app.libraryMove.value != null) return null;
    return FieldRow(
      leading: const Icon(Icons.travel_explore),
      title: tr('Find them on your sources'),
      help: plural(waiting.length, '1 title', '{n} titles'),
      control: _go(context),
      small: true,
      onTap: app.findImported,
    );
  }

  Widget _undoRow(BuildContext context, MihonDone l) => FieldRow(
        leading: const Icon(Icons.undo),
        title: tr('Undo the last import…'),
        help: '${dayLabel(context, DateUtils.dateOnly(l.at))} · ${plural(l.titles, '1 title', '{n} titles')}',
        control: _go(context),
        small: true,
        onTap: _undo,
      );

  List<Object> _holds(BuildContext context, MihonLook l) {
    Widget value(String s) => Text(s, style: TextStyle(color: Palette(context).muted));
    final history = app.settings.b('priv.history');
    final offers = {for (final s in l.sources) s.id: _offer(s.name)};
    final open = [for (final o in offers.values) if (o != null && !_installing.contains(o.entry.id)) o];
    return [
      Section(children: [
        FieldRow(
            leading: const Icon(Icons.collections_bookmark_outlined),
            title: tr('Titles'),
            help: l.onlyRead == 0 ? '' : plural(l.onlyRead, "1 more isn't in Mihon's library: what you read goes to History", "{n} more aren't in Mihon's library: what you read goes to History"),
            control: value('${l.titles}'),
            small: true),
        if (l.categories.isNotEmpty)
          FieldRow(leading: const Icon(Icons.label_outline), title: tr('Categories'), help: l.categories.join(', '), helpLines: 2, control: value('${l.categories.length}'), small: true),
        FieldRow(
            leading: const Icon(Icons.done_all),
            title: tr('Chapters read'),
            help: history ? '' : tr('Left out: history is off in Hon'),
            control: value('${l.read}'),
            small: true),
      ]),
      LazySection(
        title: tr('Sources'),
        trailing: open.length < 2 ? null : TextButton(onPressed: () => _install(open), child: Text(tr('Install all {n}', {'n': open.length}))),
        rows: l.sources.length,
        row: (context, i) {
          final s = l.sources[i], have = _sourceNamed(s.name), offer = offers[s.id];
          return FieldRow(
            key: ValueKey(s.id),
            leading: ExtensionIcon(have != null ? app.extensions.looksOf(have) : offer?.entry.entry ?? const {}, size: 32),
            leadingWidth: 32,
            title: s.name,
            help: [
              plural(s.titles, '1 title', '{n} titles'),
              if (have == null && offer == null) tr('No extension'),
            ].join(' · '),
            control: have != null
                ? value(tr('Extension ready'))
                : offer == null
                    ? const SizedBox.shrink()
                    : _installing.contains(offer.entry.id)
                        ? const Spinner(size: 20)
                        : AppButton(null, tr('Install'), () => _install([offer]), prominent: false),
            small: true,
          );
        },
      ),
    ];
  }

  String? _sourceNamed(String name) => app.sources.values.where((s) => siteKey(s.name) == siteKey(name)).firstOrNull?.id;

  ({RepoEntry entry, Repo repo})? _offer(String name) =>
      _sourceNamed(name) != null ? null : app.extensions.listed.where((x) => siteKey(x.entry.name) == siteKey(name)).firstOrNull;

  List<Object> _done(BuildContext context, MihonResult r) {
    return [
      if (app.libraryMove.value case final m?) MoveBanner(m),
      Section(children: [
        FieldRow(
            leading: const Icon(Icons.done),
            title: plural(r.added, 'Imported 1 title', 'Imported {n} titles'),
            help: r.there == 0 ? '' : plural(r.there, '1 was already in the library', '{n} were already in the library'),
            control: const SizedBox.shrink(),
            small: true),
        ?_find(context),
        if (_last case final l? when r.added > 0 || r.readings > 0) _undoRow(context, l),
      ]),
    ];
  }
}
