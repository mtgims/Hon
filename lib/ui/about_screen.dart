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

(IconData, String) _kind(String kind) => switch (kind) {
      'Added' => (Icons.auto_awesome_outlined, tr('New', const {}, 'changes')),
      'Changed' => (Icons.trending_up, tr('Improved')),
      'Fixed' => (Icons.build_outlined, tr('Fixed')),
      'Removed' => (Icons.remove_circle_outline, tr('Removed')),
      'Deprecated' => (Icons.schedule, tr('Going away')),
      'Security' => (Icons.shield_outlined, tr('Security')),
      'Internal' => (Icons.code, tr('For developers')),
      _ => (Icons.label_outline, kind),
    };

final _headline = RegExp(r'^\*\*(.+?)\*\*\s*(.*)$');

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

/// What's new and improved first, each change under its headline; a long list of fixes is folded.
class ReleaseChanges extends StatefulWidget {
  final Release release;
  const ReleaseChanges(this.release, {super.key});
  @override
  State<ReleaseChanges> createState() => _ReleaseChangesState();
}

class _ReleaseChangesState extends State<ReleaseChanges> {
  static const _fewFixes = 3;
  var _fixes = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final groups = [
      for (final k in changeKinds.keys)
        for (final g in widget.release.groups)
          if (g.kind == k && g.items.isNotEmpty) g,
      for (final g in widget.release.groups)
        if (!changeKinds.containsKey(g.kind) && g.items.isNotEmpty) g,
    ];

    Widget title(IconData icon, String label, {Widget? trailing}) => Row(children: [
          Icon(icon, size: 18, color: p.s.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: text.titleSmall?.copyWith(color: p.s.primary, fontWeight: FontWeight.w700))),
          ?trailing,
        ]);

    Widget change(String s) {
      final m = _headline.firstMatch(s);
      if (m == null) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 10, 0),
              child: Text('•', style: text.bodyMedium?.copyWith(color: p.muted)),
            ),
            Expanded(child: Text.rich(_inline(context, s), style: text.bodyMedium?.copyWith(height: 1.4))),
          ]),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m[1]!.replaceFirst(RegExp(r'[.,]$'), ''), style: text.bodyLarge?.copyWith(fontWeight: FontWeight.w700)),
          if (m[2]!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text.rich(_inline(context, m[2]!), style: text.bodyMedium?.copyWith(color: p.muted, height: 1.4)),
          ],
        ]),
      );
    }

    Widget group(ChangeGroup g) {
      final (icon, label) = _kind(g.kind);
      final folds = g.kind == 'Fixed' && g.items.length > _fewFixes;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (folds)
          MergeSemantics(
            child: Semantics(
              expanded: _fixes,
              child: InkWell(
                onTap: () => setState(() => _fixes = !_fixes),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: title(icon, plural(g.items.length, '1 fix', '{n} fixes'),
                        trailing: Icon(_fixes ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: p.muted)),
                  ),
                ),
              ),
            ),
          )
        else
          Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 10), child: title(icon, label)),
        if (!folds || _fixes)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final i in g.items) change(i)]),
          ),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final g in groups) group(g)]),
    );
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
                title: tr('Licenses'),
                help: tr('GNU GPL 3.0 or later'),
                small: true,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LicensesPage(version: info?.version))),
                control: const Icon(Icons.chevron_right),
              ),
              FieldRow(
                title: tr('Catalogue by MangaBaka'),
                help: mangaBakaSite.host,
                small: true,
                onTap: () => launchUrl(mangaBakaSite, mode: LaunchMode.externalApplication),
                control: const Icon(Icons.open_in_new, size: 20),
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
