import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/backup.dart';
import '../core/l10n.dart';
import '../core/settings.dart' show options;
import '../platform/pick_files.dart';
import '../platform/save_file.dart';
import 'day_table.dart' show dayLabel;
import 'kit/kit.dart';
import 'settings_screen.dart' show OptTile;
import 'tokens.dart';
import 'widgets.dart';

String _when(BuildContext context, DateTime at) => '${dayLabel(context, DateUtils.dateOnly(at))}, ${TimeOfDay.fromDateTime(at).format(context)}';

Future<void> exportBackup(BuildContext context) async {
  try {
    final now = DateTime.now().toIso8601String().substring(0, 10);
    final to = await saveBytes('Hon $now.$backupExtension', await app.backups.make(), mime: 'application/octet-stream');
    if (to != null && context.mounted) toast(context, tr('Saved to {path}', {'path': to}));
  } on StateError catch (e) {
    if (context.mounted) toast(context, e.message);
  } on Exception catch (e) {
    if (context.mounted) toast(context, '$e');
  }
}

/// Asks for a backup, then shows what's in it.
Future<void> importBackup(BuildContext context) async {
  final BackupLook look;
  try {
    final file = await pickFile(maxBytes: BackupLook.maxBytes);
    if (file == null) return;
    look = await Backups.look(file);
  } on FormatException catch (e) {
    if (context.mounted) toast(context, e.message);
    return;
  } on Exception catch (e) {
    if (context.mounted) toast(context, '$e');
    return;
  }
  if (context.mounted) await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ImportBackupScreen(look)));
}

/// What a backup holds, how it comes in, and how that went.
class ImportBackupScreen extends StatefulWidget {
  final BackupLook look;
  const ImportBackupScreen(this.look, {super.key});
  @override
  State<ImportBackupScreen> createState() => _ImportBackupScreenState();
}

class _ImportBackupScreenState extends State<ImportBackupScreen> {
  bool _add = true;
  List<NotInstalled>? _left;
  String? _error;

  Future<void> _run(Future<List<NotInstalled>> Function() restore) async {
    setState(() => _error = null);
    try {
      final left = await restore();
      if (mounted) setState(() => _left = left);
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: (context) => ListenableBuilder(listenable: app.backups, builder: _body)));

  Widget _body(BuildContext context, Widget? _) {
    final busy = app.backups.busy, l = widget.look, at = app.backups.installing;
    return PopScope(
      canPop: !busy,
      child: Pane(
        title: tr('Import a full backup'),
        onBack: () => Navigator.of(context).maybePop(),
        fab: busy || _left != null ? null : PaneButton(Icons.settings_backup_restore, _add ? tr('Add') : tr('Replace'), () => _run(() => app.restoreBackup(l, add: _add))),
        body: busy
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Spinner(),
                const SizedBox(height: 16),
                Text(at == null ? tr('Bringing your backup in…') : plural(at.$2, 'Installing 1 extension', 'Installing extensions: {done} of {n}', {'done': at.$1})),
              ]))
            : _list(context, l),
      ),
    );
  }

  Widget _list(BuildContext context, BackupLook l) {
    final side = isDesktop(context) ? 28.0 : 16.0;
    return SectionList(
      padding: withBarRoom(context, EdgeInsets.fromLTRB(side, side, side, _left == null ? 88 : 28)),
      maxWidth: 820,
      parts: [
        if (_error case final e?) Section(children: [FieldRow(leading: Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error), title: e, control: const SizedBox.shrink(), small: true)]),
        ...switch (_left) { null => _holds(context, l), final left => _done(context, l, left) },
      ],
    );
  }

  List<Object> _holds(BuildContext context, BackupLook l) {
    Widget row(IconData icon, String title, Object value, {String help = ''}) => FieldRow(
        leading: Icon(icon), title: title, help: help, helpLines: 3, control: Text('$value', style: TextStyle(color: Palette(context).muted)), small: true);
    Widget way(bool add, IconData icon, String title, String help) => FieldRow(
          leading: Icon(icon),
          title: title,
          help: help,
          selected: _add == add,
          control: SizedBox(width: 24, child: _add == add ? Icon(Icons.check, color: Palette(context).s.primary) : null),
          small: true,
          onTap: () => setState(() => _add = add),
        );
    return [
      Section(title: tr('How it comes in'), children: [
        way(true, Icons.library_add_outlined, tr("Add to what's here"), tr('Nothing you have goes. Chapters open where you read them last.')),
        way(false, Icons.swap_horiz, tr("Replace what's here"), [tr('You can go back in Settings › Backup and reset. Extensions stay installed.'), if (app.sync.linked) tr('It’s replaced on every linked device too.')].join(' ')),
      ]),
      Section(title: tr('What it has'), children: [
        row(Icons.event_outlined, tr('Saved'), '', help: _when(context, l.at)),
        row(Icons.collections_bookmark_outlined, tr('Titles'), l.titles),
        if (l.categories > 0) row(Icons.label_outline, tr('Categories'), l.categories),
        row(Icons.history, tr('Chapters read or started'), l.readings),
        if (l.rules > 0) row(Icons.filter_alt_outlined, tr('Filters'), l.rules),
        if (l.repos.isNotEmpty) row(Icons.dns_outlined, tr('Repos'), l.repos.length, help: l.repos.join('\n')),
        if (l.extensions.isNotEmpty) row(Icons.extension_outlined, tr('Extensions'), l.extensions.length, help: l.extensions.join(', ')),
      ]),
    ];
  }

  List<Object> _done(BuildContext context, BackupLook l, List<NotInstalled> left) => [
        Section(children: [
          FieldRow(
              leading: const Icon(Icons.done),
              title: tr('Your backup is in'),
              help: l.extensions.isEmpty ? '' : tr("Sign-ins aren't in backups: sign in again where you need to."),
              control: const SizedBox.shrink(),
              small: true),
        ]),
        if (left.isNotEmpty)
          LazySection(
            title: tr('Not installed'),
            trailing: TextButton(onPressed: () => _run(() => app.backups.install(l, add: _add)), child: Text(tr('Try again'))),
            rows: left.length,
            row: (context, i) => FieldRow(key: ValueKey(i), leading: const Icon(Icons.extension_off_outlined), title: left[i].name, help: left[i].why, helpLines: 3, control: const SizedBox.shrink(), small: true),
          ),
      ];
}

/// How often backups are saved by themselves, and where.
class AutoBackupRows extends StatefulWidget {
  const AutoBackupRows({super.key});
  @override
  State<AutoBackupRows> createState() => _AutoBackupRowsState();
}

class _AutoBackupRowsState extends State<AutoBackupRows> {
  static final _every = options.firstWhere((o) => o.key == 'backup.every');
  late final _changes = app.settings.part(_every.key);
  late bool _on = _isOn;

  bool get _isOn => app.settings.s(_every.key) != 'off';

  @override
  void initState() {
    super.initState();
    _changes.addListener(_changed);
  }

  @override
  void dispose() {
    _changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final turnedOn = _isOn && !_on;
    _on = _isOn;
    if (!turnedOn) return;
    app.autoBackup.folder.isEmpty ? unawaited(_pick()) : unawaited(_save());
  }

  Future<void> _save() => app.autoBackup.save().then((_) {}, onError: (Object _) {});

  Future<void> _pick() async {
    final storage = app.folder.storage;
    try {
      if (storage != null && !await storage.allowed() && !await storage.allow()) return;
      final to = storage != null ? await app.folder.pick() : await pickFolder();
      if (to == null || !mounted) return;
      if (!app.autoBackup.fits(to)) return toast(context, tr('Choose a folder outside your library'));
      // Hon's own folder in one every app shares isn't there yet.
      if (storage != null) await Directory(to).create(recursive: true);
      app.settings.backupDir = to;
      await _save();
    } on UnusableFolder catch (e) {
      if (mounted) toast(context, '$e');
    } on FileSystemException catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([app.autoBackup, for (final k in ['backup.every', 'backup.dir', 'backup.last']) app.settings.part(k)]),
      builder: (context, _) {
        final auto = app.autoBackup, last = app.settings.backupLast;
        return Section(children: [
          OptTile(_every),
          if (_isOn)
            FieldRow(
              leading: Icon(Icons.folder_outlined, color: auto.error == null ? null : StatusColors.bad(context)),
              title: auto.folder.isEmpty ? tr('Choose a folder…') : tr('Backup folder'),
              help: [
                if (auto.error case final e?) e else ...[
                  if (auto.folder.isNotEmpty) app.folder.shown(auto.folder),
                  if (last != null) tr('Saved {when}', {'when': _when(context, last)}),
                ],
              ].join('\n'),
              control: defaultTargetPlatform == TargetPlatform.iOS ? const SizedBox.shrink() : Icon(Icons.chevron_right, color: Palette(context).muted),
              small: true,
              onTap: defaultTargetPlatform == TargetPlatform.iOS ? null : _pick,
            ),
        ]);
      });
}
