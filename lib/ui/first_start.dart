import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/locale.dart';
import 'library_folder.dart';
import 'settings_screen.dart' show openSettings;
import 'setup.dart';
import 'shell.dart';
import 'tokens.dart';

enum _Ask { language, adult, folder }

/// What a new install asks before Hon itself shows. An update asks only what it never did.
class FirstStart extends StatefulWidget {
  const FirstStart({super.key});
  @override
  State<FirstStart> createState() => _FirstStartState();
}

class _FirstStartState extends State<FirstStart> {
  final _asks = [
    if (app.persist) ...[
      if (!app.settings.languageAsked) _Ask.language,
      // Only a new install: `about.seen` is set at the end of every first start.
      if (app.settings.raw('about.seen') == null && !app.settings.adultAsked) _Ask.adult,
      if (app.folder.mustAsk) _Ask.folder,
    ],
  ];
  var _at = 0;
  var _link = false;
  String? _adult;

  void _next() {
    setState(() => _at++);
    if (_at == _asks.length && _link) WidgetsBinding.instance.addPostFrameCallback((_) => openSettings('Sync'));
  }

  void _back() => setState(() => _at--);

  /// The system's own keeps following the system.
  void _pick(String l) => setState(() => app.settings.set('ui.language', l == systemLanguage() ? 'system' : l));

  void _languageDone({bool link = false}) {
    app.settings.languageAsked = true;
    _link = link;
    _next();
  }

  void _adultDone() {
    app.settings
      ..set('bl.adult', _adult)
      ..adultAsked = true;
    _next();
  }

  Future<void> _folderDone(bool bring) async {
    if (bring) await bringTitles(context);
    if (mounted) _next();
  }

  @override
  Widget build(BuildContext context) {
    if (_at == _asks.length) return const Shell();
    final ask = _asks[_at], back = _at == 0 ? null : _back;
    return TweenAnimationBuilder(
      key: ValueKey(ask),
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Motion.of(Motion.medium),
      builder: (_, shown, child) => Opacity(opacity: shown, child: child),
      child: switch (ask) {
        _Ask.language => _language(),
        _Ask.adult => _adults(back),
        _Ask.folder => LibraryFolderPage(first: true, step: _at, steps: _asks.length, onBack: back, onDone: _folderDone),
      },
    );
  }

  Widget _language() {
    final set = app.settings.s('ui.language'), now = languages.containsKey(set) ? set : systemLanguage();
    return SetupPage(
      title: tr('Language'),
      step: _at,
      steps: _asks.length,
      next: _languageDone,
      other: (tr('I use Hon on another device'), () => _languageDone(link: true)),
      children: [
        SetupChoices([
          for (final e in languages.entries) SetupChoice(title: e.value, selected: e.key == now, onTap: () => _pick(e.key)),
        ]),
      ],
    );
  }

  /// Neither answer is picked beforehand.
  Widget _adults(VoidCallback? back) {
    final beside = SetupPage.roomy(context);
    return SetupPage(
      title: tr('Adult content'),
      step: _at,
      steps: _asks.length,
      onBack: back,
      next: _adult == null ? null : _adultDone,
      children: [
        SetupChoices(beside: beside, [
          for (final (value, icon, label, help) in [
            ('show', Icons.visibility_outlined, tr('Show'), ''),
            ('hide', Icons.visibility_off_outlined, tr('Hide'), tr("Titles a site doesn't mark as adult still show")),
          ])
            SetupChoice(title: label, help: help, icon: icon, tall: beside, selected: value == _adult, onTap: () => setState(() => _adult = value)),
        ]),
      ],
    );
  }
}
