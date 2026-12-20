import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/catalogue.dart' show mangaBakaSite;

import '../core/app.dart';
import '../core/changelog.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import 'kit/kit.dart';
import 'licenses_screen.dart';
import 'settings_screen.dart';
import 'tokens.dart';
import 'updates_screen.dart';

/// From bundled assets; nothing is fetched.
class AppInfo {
  final String version;
  final Changelog log;
  const AppInfo(this.version, this.log);

  static AppInfo? _cached;
  static AppInfo? get cached => _cached;

  /// Only finished loads are cached, so one that never completes (a widget test's fake clock)
  /// doesn't block later calls.
  static Future<AppInfo> get() async => _cached ??= AppInfo(
        pubspecVersion(await rootBundle.loadString('pubspec.yaml', cache: false)) ?? '0.0.0',
        // Decoded here: loadString moves anything past 50 KB to an isolate, which takes longer
        // than the decode and finishes at a different moment once the file grows past it.
        Changelog.parse(utf8.decode((await rootBundle.load('CHANGELOG.md')).buffer.asUint8List())),
      );

  @visibleForTesting
  static set testValue(AppInfo? i) => _cached = i;
}

List<String> get _months => [tr('January'), tr('February'), tr('March'), tr('April'), tr('May'), tr('June'), tr('July'), tr('August'), tr('September'), tr('October'), tr('November'), tr('December')];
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

/// `code`, **bold** and [link](url); links show their text.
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
          style: TextStyle(fontFamily: 'monospace', fontSize: TextSizes.code, backgroundColor: p.raised)));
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

/// Grouped as New, Changed, Fixed, …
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
            Section(title: tr('Hon'), children: [
              FieldRow(
                title: tr('Version'),
                small: true,
                control: SelectableText(info?.version ?? '…', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              const UpdateRow(),
              FieldRow(
                title: tr('License'),
                help: tr('GNU GPL 3.0 or later'),
                control: OutlinedButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LicensesPage(version: info?.version))),
                  child: Text(tr('Licenses…')),
                ),
              ),
              FieldRow(
                title: tr('Catalogue data'),
                control: TextButton(
                  onPressed: () => launchUrl(mangaBakaSite, mode: LaunchMode.externalApplication),
                  child: const Text('MangaBaka'),
                ),
              ),
            ]),
            Section(title: tr("What's new"), children: [OptTile(_opt('about.whatsNew')), OptTile(_opt('about.internal'))]),
            if (snap.hasError)
              Section(children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr('The changelog could not be read: {error}', {'error': snap.error}), style: TextStyle(color: p.s.error)),
                ),
              ]),
            if (info != null)
              for (final r in info.log.releases.map(_visible))
                if (!r.isEmpty)
                  Section(
                    title: r.unreleased ? tr('Not released yet') : tr('Version {version}', {'version': r.version}),
                    help: r.unreleased ? tr('Changes waiting for the next version') : (r.date == null ? null : _day(r.date!)),
                    trailing: r.version == info.version ? _Badge(tr('Installed', const {}, 'version'), p.s.primary) : null,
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
        decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(Radii.pill)),
        child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
      );
}

/// Once per update: the changes since the version last run. A fresh install only records its
/// version.
Future<void> checkWhatsNew(BuildContext context) async {
  final AppInfo info;
  try {
    info = await AppInfo.get();
  } catch (_) {
    return; // no bundled changelog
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
  await showDialog<void>(context: context, animationStyle: Motion.popup, builder: (_) => WhatsNewDialog(info.version, news));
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
      title: Text(tr("What's new in {version}", {'version': version})),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            for (final r in releases) ...[
              if (releases.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(tr('Version {version}', {'version': r.version}), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: p.muted)),
                ),
              ReleaseChanges(r),
            ],
          ]),
        ),
      ),
      actions: [
        // One row even when narrow; a long label wraps instead of stacking the buttons.
        Row(spacing: 8, children: [
          for (final (label, filled, onPressed) in [
            (tr("Don't show again"), false, () {
              app.settings.set('about.whatsNew', false);
              Navigator.pop(context);
            }),
            (tr('View more'), false, () {
              Navigator.pop(context);
              openSettings('About');
            }),
            (tr('Close'), true, () => Navigator.pop(context)),
          ])
            Expanded(
              child: (filled ? FilledButton.new : TextButton.new)(
                onPressed: onPressed,
                style: ButtonStyle(padding: WidgetStatePropertyAll(const EdgeInsets.symmetric(horizontal: 8, vertical: 8))),
                child: Text(label, textAlign: TextAlign.center),
              ),
            ),
        ]),
      ],
    );
  }
}
