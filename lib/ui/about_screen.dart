import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/changelog.dart';
import '../core/settings.dart';
import 'desktop.dart';
import 'licenses_screen.dart';
import 'settings_screen.dart';
import 'updates_screen.dart';

/// Version and changelog come from bundled assets; nothing is fetched.
class AppInfo {
  final String version;
  final Changelog log;
  const AppInfo(this.version, this.log);

  static AppInfo? _cached;
  static AppInfo? get cached => _cached;

  /// Only a finished load is kept, so one that never completes (as in a widget
  /// test's fake clock) does not block later calls.
  static Future<AppInfo> get() async => _cached ??= AppInfo(
        pubspecVersion(await rootBundle.loadString('pubspec.yaml', cache: false)) ?? '0.0.0',
        Changelog.parse(await rootBundle.loadString('CHANGELOG.md', cache: false)),
      );

  @visibleForTesting
  static set testValue(AppInfo? i) => _cached = i;
}

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
String _day(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

const _icons = <String, IconData>{
  'Added': Icons.auto_awesome_outlined,
  'Changed': Icons.tune,
  'Fixed': Icons.build_outlined,
  'Removed': Icons.remove_circle_outline,
  'Deprecated': Icons.schedule,
  'Security': Icons.shield_outlined,
  'Internal': Icons.code,
};

/// `code`, **bold** and [link](url) inside one change. Links show their text.
TextSpan _inline(BuildContext context, String s) {
  final p = Palette(context);
  final re = RegExp(r'`([^`]+)`|\*\*(.+?)\*\*|\[([^\]]+)\]\(([^)\s]+)\)');
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in re.allMatches(s)) {
    if (m.start > at) spans.add(TextSpan(text: s.substring(at, m.start)));
    if (m.group(1) != null) {
      spans.add(TextSpan(
          text: m.group(1),
          style: TextStyle(fontFamily: 'monospace', fontSize: 13, backgroundColor: p.raised)));
    } else if (m.group(2) != null) {
      spans.add(TextSpan(text: m.group(2), style: const TextStyle(fontWeight: FontWeight.w700)));
    } else {
      spans.add(TextSpan(text: m.group(3)));
    }
    at = m.end;
  }
  if (at < s.length) spans.add(TextSpan(text: s.substring(at)));
  return TextSpan(children: spans);
}

/// The changes of one release, grouped as New, Changed, Fixed, …
class ReleaseChanges extends StatelessWidget {
  final Release release;
  const ReleaseChanges(this.release, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final groups = [
      for (final k in changeKinds.keys)
        for (final g in release.groups)
          if (g.kind == k && g.items.isNotEmpty) g,
      for (final g in release.groups)
        if (!changeKinds.containsKey(g.kind) && g.items.isNotEmpty) g,
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final g in groups)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(_icons[g.kind] ?? Icons.label_outline, size: 16, color: p.s.primary),
              const SizedBox(width: 6),
              Text(changeKinds[g.kind] ?? g.kind,
                  style: text.labelLarge?.copyWith(color: p.s.primary, fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 6),
            for (final i in g.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 10, 0),
                    child: Text('•', style: text.bodyMedium?.copyWith(color: p.muted)),
                  ),
                  Expanded(child: Text.rich(_inline(context, i), style: text.bodyMedium?.copyWith(height: 1.4))),
                ]),
              ),
          ]),
        ),
    ]);
  }
}

Release _visible(Release r) => app.settings.b('about.internal') ? r : r.forUsers();

Opt _opt(String key) => options.firstWhere((o) => o.key == key);

class AboutPage extends StatefulWidget {
  const AboutPage({super.key});
  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final Future<AppInfo> _info = AppInfo.get();

  @override
  Widget build(BuildContext context) => FutureBuilder<AppInfo>(
        future: _info,
        initialData: AppInfo.cached,
        builder: (context, snap) {
          final info = snap.data, p = Palette(context);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Section(title: 'Hon', children: [
              FieldRow(
                title: 'Version',
                help: 'A reader for your manga and comics library',
                small: true,
                control: SelectableText(info?.version ?? '…', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              const UpdateRow(),
              FieldRow(
                title: 'License',
                help: 'Free software under the GNU GPL, version 3 or later: use, study, change and share it. '
                    'Changed versions you share must stay free too',
                control: OutlinedButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LicensesPage(version: info?.version))),
                  child: const Text('Licenses…'),
                ),
              ),
            ]),
            Section(title: "What's new", children: [OptTile(_opt('about.whatsNew')), OptTile(_opt('about.internal'))]),
            if (snap.hasError)
              Section(children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('The changelog could not be read: ${snap.error}', style: TextStyle(color: p.s.error)),
                ),
              ]),
            if (info != null)
              for (final r in info.log.releases.map(_visible))
                if (!r.isEmpty)
                  Section(
                    title: r.unreleased ? 'Not released yet' : 'Version ${r.version}',
                    help: r.unreleased ? 'Changes waiting for the next version' : (r.date == null ? null : _day(r.date!)),
                    trailing: r.version == info.version ? _Badge('Installed', p.s.primary) : null,
                    children: [ReleaseChanges(r)],
                  ),
          ]);
        },
      );
}

class _Badge extends StatelessWidget {
  final String label;
  final Color color;
  const _Badge(this.label, this.color);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(20)),
        child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
      );
}

/// Once per update: the changes since the version this install last ran.
/// A fresh install only records its version.
Future<void> checkWhatsNew(BuildContext context) async {
  final AppInfo info;
  try {
    info = await AppInfo.get();
  } catch (_) {
    return; // no bundled changelog: nothing to show
  }
  final s = app.settings, seen = s.raw('about.seen');
  if (seen == info.version) return;
  s.set('about.seen', info.version);
  if (seen is! String || !isVersion(seen) || !s.b('about.whatsNew')) return;
  final news = [
    for (final r in info.log.between(seen, info.version).map(_visible))
      if (!r.isEmpty) r
  ];
  if (news.isEmpty || !context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => WhatsNewDialog(info.version, news));
}

class WhatsNewDialog extends StatelessWidget {
  final String version;
  final List<Release> releases;
  const WhatsNewDialog(this.version, this.releases, {super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme, p = Palette(context);
    return AlertDialog(
      insetPadding: isDesktop(context) ? null : const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text("What's new in $version"),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            for (final r in releases) ...[
              if (releases.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text('Version ${r.version}', style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: p.muted)),
                ),
              ReleaseChanges(r),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            app.settings.set('about.whatsNew', false);
            Navigator.pop(context);
          },
          child: const Text("Don't show again"),
        ),
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            openSettings('About');
          },
          child: const Text('Full changelog'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
      ],
    );
  }
}
