import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/linked_folders.dart';
import '../core/work.dart';
import '../platform/pick_files.dart' show pickFolder;
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart';

/// At the start, where Hon asks for the library's folder: which one, the first time or when it
/// can't be opened any more, and whether to go on with a move that was cut off.
Future<void> checkLibraryFolder(BuildContext context) async {
  final f = app.folder;
  if (f.storage == null) return;
  if (f.mustAsk) return askLibraryFolder(context, first: true);
  if (!await f.reachable()) {
    if (context.mounted) await askLibraryFolder(context, lost: true);
  } else if (f.rest.isNotEmpty && context.mounted) {
    final go = await confirm(context, tr('Go on moving your library?'), tr('Some titles are still in {folder}.', {'folder': _old(f.named)}),
        ok: tr('Move titles'), cancel: tr('Later'));
    if (go && context.mounted) await bringTitles(context);
  }
}

String _old(String Function(String) name) => app.folder.rest.map(name).join(', ');

/// Which folder the library goes in. [first]: an answer is needed. [lost]: the one it's in
/// can't be opened.
Future<void> askLibraryFolder(BuildContext context, {bool first = false, bool lost = false}) async {
  final home = await app.folder.storage!.home();
  if (!context.mounted) return;
  final bring = await showDialog<bool>(
    context: context,
    barrierDismissible: !first,
    animationStyle: Motion.popup,
    builder: (_) => _FolderDialog(home: home, first: first, lost: lost),
  );
  if ((bring ?? false) && context.mounted) await bringTitles(context);
}

enum _Place { home, picked, own }

class _FolderDialog extends StatefulWidget {
  final String home;
  final bool first, lost;
  const _FolderDialog({required this.home, required this.first, required this.lost});
  @override
  State<_FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<_FolderDialog> {
  final _folder = app.folder, _storage = app.folder.storage!;
  late _Place _place;
  String? _picked;
  late String _note = widget.lost ? tr("Hon can't open {folder}", {'folder': _folder.named(_folder.path)}) : '';
  var _busy = false;

  @override
  void initState() {
    super.initState();
    final now = _folder.path;
    if (widget.first && p.equals(now, _folder.own) || p.equals(now, widget.home)) {
      _place = _Place.home;
    } else if (p.equals(now, _folder.own)) {
      _place = _Place.own;
    } else {
      _place = _Place.picked;
      _picked = now;
    }
  }

  void _say(Object note) => setState(() => _note = '$note');

  Future<void> _pick() async {
    try {
      final picked = await _folder.pick();
      if (picked == null || !mounted) return;
      setState(() {
        _picked = picked;
        _place = _Place.picked;
        _note = '';
      });
    } on UnusableFolder catch (e) {
      if (mounted) _say(e);
    }
  }

  Future<void> _use() async {
    final to = switch (_place) { _Place.home => widget.home, _Place.picked => _picked!, _Place.own => _folder.own };
    setState(() => _busy = true);
    try {
      if (_place != _Place.own && !await _storage.allowed() && !await _storage.allow()) {
        _place = _Place.own;
        _note = tr('Without access to files, only the folder inside the app works.');
        return;
      }
      await app.library.scan();
      final n = p.equals(to, _folder.path) ? 0 : app.library.items.length;
      if (!mounted) return;
      final bring = n == 0 ? false : await _askBring(n, to);
      if (bring == null) return;
      await _folder.use(to, bring: bring);
      if (mounted) Navigator.pop(context, bring);
    } on FileSystemException catch (e) {
      _note = tr("Hon can't write to {folder}: {error}", {'folder': _folder.named(to), 'error': whyFile(e)});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Null to go back.
  Future<bool?> _askBring(int n, String to) => showDialog<bool>(
        context: context,
        animationStyle: Motion.popup,
        builder: (c) => AlertDialog(
          title: Text(plural(n, 'Move 1 title to {folder}?', 'Move {n} titles to {folder}?', {'folder': _folder.named(to)})),
          content: Text(tr("Titles left where they are don't show in the library.")),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Leave them'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Move titles'))),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    Widget option(_Place place, String title, String help, VoidCallback onTap) => ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          title: Text(title),
          subtitle: Text(help),
          trailing: place == _place ? Icon(Icons.check, color: Palette(context).s.primary) : null,
          selected: place == _place,
          onTap: _busy ? null : onTap,
        );
    void choose(_Place x) => setState(() {
          _place = x;
          _note = '';
        });
    return PopScope(
      canPop: !widget.first && !_busy,
      child: AlertDialog(
        title: Text(widget.first ? tr('Where should Hon keep your library?') : tr('Library folder')),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(_note, style: TextStyle(color: Palette(context).s.error)),
            ),
          option(_Place.home, tr('{name} folder', {'name': p.basename(widget.home)}), _folder.shown(widget.home), () => choose(_Place.home)),
          option(_Place.picked, tr('Choose a folder…'), _picked == null ? tr('Anywhere, or on an SD card') : _folder.shown(_picked!), _pick),
          option(_Place.own, tr('Inside the app'), tr('Hidden from file apps, and deleted with Hon'), () => choose(_Place.own)),
        ]),
        actions: [
          if (!widget.first) TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(
            onPressed: _busy ? null : _use,
            // Over the label, which keeps the button's size.
            child: Stack(alignment: Alignment.center, children: [
              Opacity(opacity: _busy ? 0 : 1, child: Text(tr('Continue'))),
              if (_busy) const Spinner(size: 18),
            ]),
          ),
        ],
      ),
    );
  }
}

/// Moves what the library's old folders still hold, with its progress on screen. What a stop or
/// a failure leaves there still shows, and Settings › Library folder offers to move it.
Future<void> bringTitles(BuildContext context) async {
  while (true) {
    await app.folder.allowRest();
    if (!context.mounted) return;
    final done = await showDialog<Object>(
      context: context,
      barrierDismissible: false,
      animationStyle: Motion.popup,
      builder: (_) => const _MoveDialog(),
    );
    if (!context.mounted) return;
    if (done is bool) {
      final to = {'folder': app.folder.named(app.root)};
      return toast(context, done ? tr('Library moved to {folder}', to) : tr("Library copied to {folder}. The old files couldn't be deleted", to));
    }
    if (done == null) return;
    if (!await confirm(context, tr("Couldn't move everything"), whyFile(done), ok: tr('Try again'), cancel: tr('Later')) || !context.mounted) return;
  }
}

/// Closes with whether the old files are gone, what went wrong, or null once stopped.
class _MoveDialog extends StatefulWidget {
  const _MoveDialog();
  @override
  State<_MoveDialog> createState() => _MoveDialogState();
}

class _MoveDialogState extends State<_MoveDialog> {
  final _stop = Stop();
  MoveProgress? _at;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    unawaited(AppWindow.keepAwake(true));
    Object? done;
    try {
      done = await app.folder.bringRest(_stop, progress: (d) {
        if (mounted) setState(() => _at = d);
      });
    } on Stopped {
      // What's left can be moved later.
    } on Exception catch (e) {
      done = e;
    } finally {
      unawaited(AppWindow.keepAwake(false));
    }
    if (mounted) Navigator.pop(context, done);
  }

  @override
  void dispose() {
    _stop.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final at = _at, left = at?.left;
    return PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(tr('Moving your library')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            ProgressBar(value: at?.done),
            const SizedBox(height: Gaps.min),
            Text(at == null || at.total == 0 ? '${((at?.done ?? 0) * 100).floor()}%' : plural(at.total, '{done} of 1 title', '{done} of {n} titles', {'done': at.titles})),
            // Its line is there from the start, so the window keeps its size.
            Text(left == null ? '' : timeLeft(left), style: RowText.help(context)),
          ]),
          actions: [
            TextButton(onPressed: _stop.stopped ? null : () => setState(_stop.stop), child: Text(tr('Stop'))),
          ],
        ),
      );
  }
}

/// Settings › Downloads › Library folder, where Hon asks for it.
class LibraryFolderRow extends StatelessWidget {
  const LibraryFolderRow({super.key});

  @override
  Widget build(BuildContext context) => Watch(
        on: [for (final k in ['dl.dir', 'lib.rest', 'ui.layout', 'ui.style']) app.settings.part(k)],
        builder: (context, _) {
          final f = app.folder;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FieldRow(
              title: tr('Library folder'),
              help: f.shown(f.path),
              onTap: () => askLibraryFolder(context),
              small: true,
              control: Icon(Icons.folder_open, size: 20, color: Palette(context).muted),
            ),
            if (f.rest.isNotEmpty)
              FieldRow(
                title: tr('Titles still to move'),
                help: _old(f.shown),
                small: true,
                control: TextButton(onPressed: () => bringTitles(context), child: Text(tr('Move titles'))),
              ),
          ]);
        },
      );
}

/// A folder whose titles are read where they are, under Library folder.
class LinkedFolderRow extends StatelessWidget {
  final LinkedFolder f;
  const LinkedFolderRow(this.f, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.linked, app.shelf]),
        builder: (c, _) => FieldRow(
          title: _name(f),
          help: '${_state(f)} · ${app.folder.shown(f.path)}',
          small: true,
          onTap: () => showActions(c, _menu(context, f)),
          control: Icon(moreIcon(c), size: 20, color: Palette(c).muted),
        ),
      );

  static String _name(LinkedFolder f) => p.basename(app.folder.shown(f.path));

  static String _state(LinkedFolder f) => f.closed ? tr('No access') : f.there == false ? tr('Not connected') : plural(app.linked.countIn(f), '1 title', '{n} titles');

  List<MenuAct> _menu(BuildContext context, LinkedFolder f) => [
        MenuAct.header(_name(f)),
        MenuAct(app.linked.checking(f) ? tr('Checking…') : tr('Check now'), app.linked.checking(f) ? null : () => _check(context, f), icon: Icons.refresh),
        MenuAct(tr('Find folder…'), () => _find(context, f), icon: Icons.folder_open),
        MenuAct(tr('Stop reading this folder…'), () => _forget(context, f), icon: Icons.link_off, danger: true),
      ];

  Future<void> _check(BuildContext context, LinkedFolder f) async {
    if (f.closed) await app.folder.askToOpen(f.path);
    await app.linked.check(f);
    if (context.mounted) toast(context, _state(f));
  }

  Future<void> _find(BuildContext context, LinkedFolder f) async {
    try {
      final storage = app.folder.storage, to = storage == null ? await pickFolder() : await storage.pick();
      if (to == null || !await app.folder.askToOpen(to)) return;
      await app.linked.moved(f, to);
    } on Exception catch (e) {
      if (context.mounted) toast(context, '$e');
    }
  }

  Future<void> _forget(BuildContext context, LinkedFolder f) async {
    if (await confirm(context, tr('Stop reading “{name}”?', {'name': _name(f)}), tr('Its titles leave the library. The files stay.'), ok: tr('Stop reading'), danger: true)) {
      await app.linked.forget(f);
    }
  }
}
