import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/settings.dart';
import '../core/updates.dart';
import '../core/l10n.dart';
import 'about_screen.dart';
import 'desktop.dart';
import 'settings_screen.dart';
import 'tokens.dart';
import 'widgets.dart';

bool updateOptApplies(Opt o) => o.key != 'update.metered' || Platform.isAndroid;

void _openReleases() => launchUrl(Uri.parse(releasesPage), mode: LaunchMode.externalApplication);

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
                title: tr("This copy doesn't update itself"),
                control: OutlinedButton(onPressed: _openReleases, child: Text(tr('Releases page'))),
              ),
            ]);
          }
          final busy = u.phase == UpdatePhase.checking || u.phase == UpdatePhase.downloading;
          final checked = u.lastChecked;
          final status = switch (u.phase) {
            UpdatePhase.checking => tr('Looking for a new version…'),
            UpdatePhase.upToDate => checked == null ? tr('Up to date') : tr('Up to date · checked {when}', {'when': timeAgo(checked)}),
            UpdatePhase.downloading => _downloading(u),
            UpdatePhase.available => tr('Version {version} is out', {'version': u.offer!.version}),
            UpdatePhase.ready || UpdatePhase.installing => tr('Version {version} is ready', {'version': u.offer!.version}),
            UpdatePhase.idle => checked == null ? tr('Not checked yet') : tr('Checked {when}', {'when': timeAgo(checked)}),
          };
          final showOffer = u.offer != null && u.phase.index >= UpdatePhase.available.index;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Section(title: tr('Hon'), children: [
              FieldRow(
                title: tr('Version {version}', {'version': version}),
                help: status,
                small: _mainAction(u) == null,
                control: switch (u.phase) {
                  UpdatePhase.checking => const Spinner(size: 22),
                  UpdatePhase.downloading => SizedBox(
                      width: 120,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Radii.xs),
                        child: LinearProgressIndicator(value: u.total == 0 ? null : u.done / u.total, minHeight: 6),
                      ),
                    ),
                  _ => _mainAction(u) ?? OutlinedButton(onPressed: busy ? null : () => u.check(manual: true), child: Text(tr('Check now'))),
                },
              ),
              if (u.error.isNotEmpty && !showOffer)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: Text(u.error, style: text.bodySmall?.copyWith(color: pal.s.error)),
                ),
              if (showOffer) _Offer(u),
              if (isTestBuild)
                FieldRow(
                  title: tr('Test build'),
                  control: SizedBox.shrink(),
                ),
              if (u.blockedReason != null)
                FieldRow(
                  title: tr("Can't install by itself"),
                  help: '${u.blockedReason}',
                  control: OutlinedButton(onPressed: _openReleases, child: Text(tr('Releases page'))),
                ),
              if (u.target case FolderTarget t when Directory(t.previous).existsSync())
                FieldRow(
                  title: tr('Previous version'),
                  help: t.previous,
                  control: const SizedBox.shrink(),
                ),
              if (u.target case AppImageTarget t when File(t.previous).existsSync())
                FieldRow(
                  title: tr('Previous version'),
                  help: t.previous,
                  control: const SizedBox.shrink(),
                ),
            ]),
            Section(title: tr('Settings'), children: [
              for (final o in options)
                if (o.group == 'Hon updates' && updateOptApplies(o)) OptTile(o, key: ValueKey(o.key)),
            ]),
          ]);
        },
      );
}

String _downloading(Updater u) {
  final f = u.total == 0 ? null : u.done / u.total;
  return '${tr('Downloading · {done} of {total} MB', {'done': _mb(u.done), 'total': _mb(u.total)})}${f == null ? '' : ' · ${(f * 100).floor()}%'}';
}

/// Takes the place of "Check now".
Widget? _mainAction(Updater u) {
  final m = u.offer;
  if (m == null) return null;
  if (u.phase == UpdatePhase.available) {
    if (u.blockedReason != null || (m.files.isNotEmpty && m.files[u.target?.asset] == null)) return null;
    return FilledButton(
        onPressed: () => u.download(manual: true),
        child: Text(u.waitingForWifi ? tr('Download now') : (u.error.isEmpty ? tr('Download and install') : tr('Try again'))));
  }
  if (u.phase != UpdatePhase.ready) return null;
  if (u.target?.onClose ?? false) {
    return FilledButton(
        onPressed: () => u.install(restart: true), child: Text(u.scheduled ? tr('Restart now') : tr('Install and restart')));
  }
  if (u.needsPermission) return FilledButton(onPressed: AndroidTarget.openPermission, child: Text(tr('Allow')));
  return FilledButton(onPressed: u.install, child: Text(tr('Install now')));
}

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
          notes.add(note(tr('This version has no download for this device.')));
          actions.add(OutlinedButton(onPressed: _openReleases, child: Text(tr('Releases page'))));
        } else if (canInstall && u.waitingForWifi) {
          notes.add(note(tr('Waiting for Wi-Fi to download it.')));
        }
        if (app.settings.raw('update.skip') == m.version) {
          notes.add(note(tr('Skipped: it will not be offered by itself.')));
        } else {
          actions.add(TextButton(onPressed: u.skip, child: Text(tr('Skip this version'))));
        }
      case UpdatePhase.ready:
        if (onClose) {
          if (u.scheduled) {
            notes.add(note(tr('It will be installed when you close Hon.')));
          } else {
            actions.add(TextButton(onPressed: () => u.install(restart: false), child: Text(tr('Install when I close Hon'))));
          }
        } else if (u.needsPermission) {
          notes.add(note(tr('Allow Hon to install apps, then come back')));
        } else if (u.mode == 'auto' && !u.needsUser) {
          notes.add(note(tr('It will be installed the next time you leave Hon.')));
        }
      case UpdatePhase.installing:
        notes.add(note(tr('Installing… Hon closes when Android replaces it.')));
      default:
        break;
    }
    if (u.error.isNotEmpty) notes.add(note(u.error, error: true));
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(color: pal.s.primary.withValues(alpha: .07), borderRadius: BorderRadius.circular(Radii.md)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Text(tr("What's new in {version}", {'version': m.version}), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        ),
        if (!release.isEmpty) ReleaseChanges(release) else const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ...notes,
            if (actions.isNotEmpty) Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: actions),
          ]),
        ),
      ]),
    );
  }
}

/// Once per version, when an update needs the user.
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
    String label = tr('See');
    VoidCallback action = () => openSettings('Hon updates');
    if (u.wantsAttention) {
      if (u.phase == UpdatePhase.available) {
        message = tr('Hon {version} is out', {'version': m.version});
      } else if (u.target?.onClose ?? false) {
        message = tr('Hon {version} is ready', {'version': m.version});
        label = tr('Restart now');
        action = () => u.install(restart: true);
      } else if (!u.needsPermission) {
        message = tr('Hon {version} is ready to install', {'version': m.version});
        label = tr('Install');
        action = u.install;
      } else {
        message = tr('Hon {version} is ready. Allow it to install updates', {'version': m.version});
      }
    } else if (u.scheduled && u.mode == 'auto') {
      message = tr('Hon {version} will be installed when you close it', {'version': m.version});
      label = tr('Restart now');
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
            title: tr('Hon updates'),
            help: !u.supported
                ? tr("This copy doesn't update itself")
                : u.offer != null && u.phase.index >= UpdatePhase.available.index
                    ? (u.phase.index >= UpdatePhase.ready.index ? tr('Version {version} is ready', {'version': u.offer!.version}) : tr('Version {version} is out', {'version': u.offer!.version}))
                    : u.phase == UpdatePhase.upToDate
                        ? tr('Up to date')
                        : tr('How Hon gets new versions'),
            onTap: () => openSettings('Hon updates'),
            small: true,
            control: const Icon(Icons.chevron_right),
          );
        },
      );
}
