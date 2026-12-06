import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/settings.dart';
import '../core/updates.dart';
import 'about_screen.dart';
import 'desktop.dart';
import 'settings_screen.dart';

/// Whether an `update.*` option means anything on this system.
bool updateOptApplies(Opt o) => o.key != 'update.metered' || Platform.isAndroid;

void _openReleases() => launchUrl(Uri.parse(releasesPage), mode: LaunchMode.externalApplication);

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  if (d.inDays == 1) return 'yesterday';
  return '${d.inDays} days ago';
}

String _mb(int b) => (b / (1024 * 1024)).toStringAsFixed(1);

class UpdatesPage extends StatelessWidget {
  const UpdatesPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.updates, app.settings]),
        builder: (context, _) {
          final u = app.updates, pal = Palette(context), text = Theme.of(context).textTheme;
          final version = AppInfo.cached?.version ?? u.current;
          if (!u.supported) {
            return Section(title: 'Hon $version', children: [
              FieldRow(
                title: "This copy doesn't update itself",
                help: 'It was built from source or by a packager, so whoever built it provides new versions. '
                    'The downloads on the releases page update themselves',
                control: OutlinedButton(onPressed: _openReleases, child: const Text('Releases page')),
              ),
            ]);
          }
          final busy = u.phase == UpdatePhase.checking || u.phase == UpdatePhase.downloading;
          final checked = u.lastChecked;
          final status = switch (u.phase) {
            UpdatePhase.checking => 'Looking for a new version…',
            UpdatePhase.upToDate => 'Up to date${checked == null ? '' : ' · checked ${_ago(checked)}'}',
            UpdatePhase.available || UpdatePhase.downloading => 'Version ${u.offer!.version} is out',
            UpdatePhase.ready || UpdatePhase.installing => 'Version ${u.offer!.version} is ready',
            UpdatePhase.idle => checked == null ? 'Not checked yet' : 'Checked ${_ago(checked)}',
          };
          final showOffer = u.offer != null && u.phase.index >= UpdatePhase.available.index;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Section(title: 'Hon', children: [
              FieldRow(
                title: 'Version $version',
                help: status,
                small: _readyAction(u) == null,
                control: u.phase == UpdatePhase.checking
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : _readyAction(u) ??
                        OutlinedButton(onPressed: busy ? null : () => u.check(manual: true), child: const Text('Check now')),
              ),
              if (u.error.isNotEmpty && !showOffer)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: Text(u.error, style: text.bodySmall?.copyWith(color: pal.s.error)),
                ),
              if (showOffer) _Offer(u),
              if (isTestBuild)
                const FieldRow(
                  title: 'Test build',
                  help: 'Besides the developers\' key, this copy trusts a throwaway key made for testing updates. '
                      'Releases never do',
                  control: SizedBox.shrink(),
                ),
              if (u.blockedReason != null)
                FieldRow(
                  title: "Can't install by itself",
                  help: '${u.blockedReason}. Download new versions from the releases page instead',
                  control: OutlinedButton(onPressed: _openReleases, child: const Text('Releases page')),
                ),
              if (u.target case FolderTarget t when Directory(t.previous).existsSync())
                FieldRow(
                  title: 'Previous version',
                  help: 'Kept in ${t.previous}. To go back to it, close Hon and rename that folder to '
                      '${p.basename(t.bundle)}, in place of the current one',
                  control: const SizedBox.shrink(),
                ),
              if (u.target case AppImageTarget t when File(t.previous).existsSync())
                FieldRow(
                  title: 'Previous version',
                  help: 'Kept as ${t.previous}. To go back to it, close Hon and rename that file to '
                      '${p.basename(t.image)}, in place of the current one',
                  control: const SizedBox.shrink(),
                ),
            ]),
            Section(title: 'Settings', children: [
              for (final o in options)
                if (o.group == 'Hon updates' && updateOptApplies(o)) OptTile(o, key: ValueKey(o.key)),
            ]),
          ]);
        },
      );
}

/// What installs the prepared version; it takes the place of "Check now".
Widget? _readyAction(Updater u) {
  if (u.phase != UpdatePhase.ready || u.offer == null) return null;
  if (u.target?.onClose ?? false) {
    return FilledButton(
        onPressed: () => u.install(restart: true), child: Text(u.scheduled ? 'Restart now' : 'Install and restart'));
  }
  if (u.needsPermission) return const FilledButton(onPressed: AndroidTarget.openPermission, child: Text('Allow'));
  return FilledButton(onPressed: u.install, child: const Text('Install now'));
}

/// The new version: what changed, and what to do about it.
class _Offer extends StatelessWidget {
  final Updater u;
  const _Offer(this.u);

  @override
  Widget build(BuildContext context) {
    final pal = Palette(context), text = Theme.of(context).textTheme, m = u.offer!;
    final release = app.settings.b('about.internal') ? m.release : m.release.forUsers();
    final file = m.files[u.target?.asset];
    final canInstall = u.blockedReason == null;
    final onClose = u.target?.onClose ?? false;
    Widget note(String s, {bool error = false}) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(s, style: text.bodyMedium?.copyWith(color: error ? pal.s.error : pal.muted)),
        );
    final actions = <Widget>[];
    final notes = <Widget>[];
    switch (u.phase) {
      case UpdatePhase.available:
        if (m.files.isNotEmpty && file == null) {
          notes.add(note('This version has no download for this device.'));
          actions.add(OutlinedButton(onPressed: _openReleases, child: const Text('Releases page')));
        } else if (canInstall) {
          if (u.waitingForWifi) notes.add(note('Waiting for Wi-Fi to download it.'));
          actions.add(FilledButton(
              onPressed: () => u.download(manual: true),
              child: Text(u.waitingForWifi ? 'Download now' : (u.error.isEmpty ? 'Download and install' : 'Try again'))));
        }
        if (app.settings.raw('update.skip') == m.version) {
          notes.add(note('Skipped: it will not be offered by itself.'));
        } else {
          actions.add(TextButton(onPressed: u.skip, child: const Text('Skip this version')));
        }
      case UpdatePhase.downloading:
        final f = u.total == 0 ? null : u.done / u.total;
        notes.add(Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: f, minHeight: 6)),
            const SizedBox(height: 6),
            Text('Downloading · ${_mb(u.done)} of ${_mb(u.total)} MB${f == null ? '' : ' · ${(f * 100).floor()}%'}',
                style: text.bodySmall?.copyWith(color: pal.muted)),
          ]),
        ));
      case UpdatePhase.ready:
        if (onClose) {
          if (u.scheduled) {
            notes.add(note('It will be installed when you close Hon.'));
          } else {
            actions.add(TextButton(onPressed: () => u.install(restart: false), child: const Text('Install when I close Hon')));
          }
        } else if (u.needsPermission) {
          notes.add(note('Allow Hon to install apps, then come back here. Android only lets it install its own updates.'));
        } else if (u.mode == 'auto' && !u.needsUser) {
          notes.add(note('It will be installed the next time you leave Hon.'));
        }
      case UpdatePhase.installing:
        notes.add(note('Installing… Hon closes when Android replaces it.'));
      default:
        break;
    }
    if (u.error.isNotEmpty) notes.add(note(u.error, error: true));
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(color: pal.s.primary.withValues(alpha: .07), borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Text('What\'s new in ${m.version}', style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        ),
        if (!release.isEmpty) ReleaseChanges(release) else const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ...notes,
            if (actions.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: actions),
          ]),
        ),
      ]),
    );
  }
}

/// A snackbar, once per version, when an update needs the user.
class UpdateNotices {
  final BuildContext Function() context;
  UpdateNotices(this.context);
  final _told = <String>{};

  void call() {
    final u = app.updates, m = u.offer;
    if (m == null) return;
    final c = context();
    if (!c.mounted) return;
    String? message;
    String label = 'See';
    VoidCallback action = () => openSettings('Hon updates');
    if (u.wantsAttention) {
      if (u.phase == UpdatePhase.available) {
        message = 'Hon ${m.version} is out';
      } else if (u.target?.onClose ?? false) {
        message = 'Hon ${m.version} is ready';
        label = 'Restart now';
        action = () => u.install(restart: true);
      } else if (!u.needsPermission) {
        message = 'Hon ${m.version} is ready to install';
        label = 'Install';
        action = u.install;
      } else {
        message = 'Hon ${m.version} is ready. Allow it to install updates';
      }
    } else if (u.scheduled && u.mode == 'auto') {
      message = 'Hon ${m.version} will be installed when you close it';
      label = 'Restart now';
      action = () => u.install(restart: true);
    }
    final key = '${m.version}/$message';
    if (message == null || !_told.add(key)) return;
    ScaffoldMessenger.maybeOf(c)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 8),
        persist: false,
        action: SnackBarAction(label: label, onPressed: action),
      ));
  }
}

class UpdateRow extends StatelessWidget {
  const UpdateRow({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.updates,
        builder: (context, _) {
          final u = app.updates;
          return FieldRow(
            title: 'Hon updates',
            help: !u.supported
                ? "This copy doesn't update itself"
                : u.offer != null && u.phase.index >= UpdatePhase.available.index
                    ? 'Version ${u.offer!.version} is ${u.phase.index >= UpdatePhase.ready.index ? 'ready' : 'out'}'
                    : u.phase == UpdatePhase.upToDate
                        ? 'Up to date'
                        : 'How Hon gets new versions',
            onTap: () => openSettings('Hon updates'),
            small: true,
            control: const Icon(Icons.chevron_right),
          );
        },
      );
}
