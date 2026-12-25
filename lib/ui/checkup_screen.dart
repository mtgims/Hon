import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../extensions/checkup.dart';
import '../extensions/checkup_run.dart';
import '../extensions/extension_source.dart';
import '../extensions/protocol.dart';
import '../platform/save_file.dart';
import 'about_screen.dart';
import 'kit/kit.dart';
import 'feed.dart' show openCheckButton;
import 'tokens.dart';
import 'widgets.dart';

/// Every installed extension's checkup, or only [only]'s.
class CheckupScreen extends StatefulWidget {
  final List<String>? only;
  const CheckupScreen({super.key, this.only});
  @override
  State<CheckupScreen> createState() => _CheckupScreenState();
}

class _CheckupScreenState extends State<CheckupScreen> {
  late final run = CheckupRun([
    for (final s in app.sources.values)
      if (s is ExtensionSource && (widget.only == null || widget.only!.contains(s.id))) s,
  ], fetch: netFetch(app.net));

  Future<String> _text() async => run.text((await AppInfo.get()).version);

  @override
  void initState() {
    super.initState();
    unawaited(run.start());
  }

  @override
  void dispose() {
    run
      ..stop()
      ..dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '-');
    final path = await saveText('hon-checkup-$stamp.txt', await _text(), mime: 'text/plain');
    if (path != null && mounted) toast(context, tr('Saved to {path}', {'path': path}));
  }

  Future<void> _report(ExtensionSource s, Checkup c) async {
    final support = supportOf(s.ext.manifest);
    if (support == null) return;
    final info = await AppInfo.get();
    final body = '<!-- What were you doing, and what happened? -->\n\n\n'
        '```\n${checkupText([c], hon: info.version, platform: platformName())}```\n';
    final link = reportLink(support, '${c.name} ${c.version}: ${_failed(c)}', body);
    await Clipboard.setData(ClipboardData(text: body));
    await launchUrl(link, mode: LaunchMode.externalApplication);
  }

  String _failed(Checkup c) =>
      [for (final s in c.steps) if (s.status == CheckStatus.fail || s.status == CheckStatus.warn) s.name.toLowerCase()].join(', ');

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: run,
        builder: (context, _) {
          final desk = isDesktop(context);
          final done = run.results.values.where((c) => c.done).length;
          return Pane(
            title: widget.only?.length == 1 ? tr('Check {name}', {'name': run.sources.firstOrNull?.name ?? ''}) : tr('Check extensions'),
            subtitle: run.running ? tr('Checking {at} of {n}', {'at': done + 1, 'n': run.sources.length}) : tr('{n} checked', {'n': done}),
            onBack: () => Navigator.of(context).maybePop(),
            actions: [
              run.running
                  ? BarAction(Icons.stop_circle_outlined, tr('Stop'), run.stop)
                  : BarAction(Icons.refresh, tr('Check again'), () => run.start()),
              BarAction(Icons.copy, tr('Copy results'), () async {
                await Clipboard.setData(ClipboardData(text: await _text()));
                if (context.mounted) toast(context, tr('Copied'));
              }),
              BarAction(Icons.save_alt, tr('Save results'), _save),
            ],
            body: ListView(
              padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)),
              children: [
                if (run.sources.isEmpty) Section(children: [FieldRow(title: tr('No extensions installed'), control: SizedBox())]),
                for (final s in run.sources) _source(s, run.results[s.id]),
              ],
            ),
          );
        },
      );

  Widget _source(ExtensionSource s, Checkup? c) {
    final support = supportOf(s.ext.manifest);
    return Section(
      title: '${s.name} ${s.ext.manifest['version'] ?? ''}',
      trailing: c == null ? null : _Mark(c.done ? c.status : null),
      children: [
        if (c == null) FieldRow(title: tr('Waiting'), small: true, control: SizedBox()),
        for (final st in c?.steps ?? const <CheckStep>[])
          FieldRow(
            leading: _Mark(st.status),
            title: st.name,
            help: [if (st.detail.isNotEmpty) st.detail, if (st.status != CheckStatus.skipped) '${st.took.inMilliseconds} ms'].join(' · '),
            small: true,
            control: const SizedBox(),
          ),
        if (c != null && c.done && c.status == CheckStatus.blocked && c.needsSignIn)
          FieldRow(title: tr('Sign in on the extension\'s page to check it'), small: true, control: SizedBox()),
        if (c != null && c.done && c.status == CheckStatus.blocked && c.refusesNetwork)
          FieldRow(title: tr('The site refuses this network: try without a VPN, or another one'), small: true, control: SizedBox()),
        if (c != null && c.done && c.status == CheckStatus.blocked && c.asksToSlowDown)
          FieldRow(title: tr('The site asks to slow down: try again later'), small: true, control: SizedBox()),
        if (c != null && c.done && c.status == CheckStatus.blocked && !c.needsSignIn && !c.refusesNetwork && !c.asksToSlowDown)
          FieldRow(
            title: tr('The site wants its browser check passed'),
            small: true,
            control: openCheckButton(s.id, () => run.start(only: [s.id])),
          ),
        if (c != null && c.done && (c.status == CheckStatus.fail || c.status == CheckStatus.warn) && support != null)
          FieldRow(
            title: tr('Tell the author'),
            small: true,
            control: OutlinedButton(onPressed: () => _report(s, c), child: Text(tr('Report a problem'))),
          ),
      ],
    );
  }
}

class _Mark extends StatelessWidget {
  final CheckStatus? status;
  const _Mark(this.status);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, color, label) = switch (status) {
      null => (Icons.hourglass_empty, cs.outline, tr('Running')),
      CheckStatus.pass => (Icons.check_circle_outline, StatusColors.ok(context), tr('Passed')),
      CheckStatus.warn => (Icons.warning_amber_rounded, StatusColors.warn(context), tr('Passed with remarks')),
      CheckStatus.fail => (Icons.error_outline, cs.error, tr('Failed')),
      CheckStatus.blocked => (Icons.shield_outlined, cs.outline, tr('Blocked')),
      CheckStatus.skipped => (Icons.remove, cs.outline, tr('Skipped')),
    };
    return Tooltip(message: label, child: Icon(icon, color: color, size: 22));
  }
}
