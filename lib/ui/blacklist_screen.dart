import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/l10n.dart';
import '../core/settings.dart' show options;
import '../platform/pick_files.dart';
import '../platform/save_file.dart';
import '../sources/source.dart';
import 'beside.dart';
import 'kit/kit.dart';
import 'rule_editor.dart';
import 'rules_table.dart';
import 'settings_screen.dart' show OptTile;
import 'tokens.dart';
import 'widgets.dart';

class BlacklistScreen extends StatefulWidget {
  const BlacklistScreen({super.key});
  @override
  State<BlacklistScreen> createState() => _BlacklistScreenState();
}

class _BlacklistScreenState extends State<BlacklistScreen> {
  String filter = '';
  final quick = TextEditingController(), _search = TextEditingController();
  late final _table = RuleTableState(remove: _remove);
  BlAction quickAction = BlAction.hide;

  @override
  void dispose() {
    quick.dispose();
    _search.dispose();
    _table.dispose();
    super.dispose();
  }

  void _add(List<BlRule> r) {
    app.settings.rules = [...app.settings.rules, ...r];
    toast(context, plural(r.length, '1 rule added', '{n} rules added'));
  }

  /// One line of the text format: `tag`, `artist=name`, `*wild*`, `/regex/`.
  void _quickAdd() {
    final r = parseBlacklistText(quick.text, list: 'Default');
    if (r.isEmpty) return;
    for (final x in r) {
      if (x.action == BlAction.hide) x.action = quickAction;
    }
    quick.clear();
    _add(r);
  }

  /// This screen's JSON export, or one pattern per line.
  List<BlRule> _parse(String s) {
    try {
      final j = jsonDecode(s);
      if (j is List) return [for (final r in j) if (r is Map) BlRule.fromJson(r)];
    } on FormatException {
      // Not JSON: a plain list.
    }
    return parseBlacklistText(s);
  }

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Future<void> _paste() async {
    final s = await promptText(context, tr('Paste a list'), lines: 10, ok: tr('Add rules'),
        help: tr('One per line: ! allow ~ blur ? dim, field=value, /regex/, *'));
    if (s != null && mounted) _add(_parse(s));
  }

  Future<void> _file() async {
    final f = await pickFile();
    if (f != null && mounted) _add(_parse(utf8.decode(f)));
  }

  String get _json => const JsonEncoder.withIndent('  ').convert([for (final r in app.settings.rules) r.toJson()]);

  Future<void> _account(Source s) => importAccountBlacklist(context, s);

  List<MenuAct> _more() => [
        MenuAct(tr('Paste a list…'), () => _run(_paste), icon: Icons.content_paste),
        MenuAct(tr('Import file…'), () => _run(_file), icon: Icons.file_open_outlined),
        for (final s in app.sources.values.where((s) => s.hasAccountBlacklist))
          MenuAct(tr('Import from my {site} account', {'site': s.name}), s.signedIn ? () => _run(() => _account(s)) : null, icon: Icons.cloud_download_outlined),
        const MenuAct.divider(),
        MenuAct(tr('Export to file…'), () => _run(() async {
              final p = await saveText('filters.json', _json);
              if (p != null && mounted) toast(context, tr('Saved to {path}', {'path': p}));
            }), icon: Icons.save_alt),
        MenuAct(tr('Copy all as JSON'), () async {
          await Clipboard.setData(ClipboardData(text: _json));
          if (mounted) toast(context, tr('Copied'));
        }, icon: Icons.copy),
        const MenuAct.divider(),
        MenuAct(tr('Delete all rules…'), () async {
          if (await confirm(context, tr('Delete every rule?'), tr('Settings › Backup and reset can bring them back.'), ok: tr('Delete'), danger: true)) await _run(app.earlierSettings.deleteRules);
        }, icon: Icons.delete_outline, danger: true),
      ];

  void _renameList(String n) async {
    final v = await promptText(context, tr('Rename list'), initial: n, ok: tr('Rename'));
    if (v == null || v.trim().isEmpty) return;
    for (final r in app.settings.rules.where((r) => r.list == n)) {
      r.list = v.trim();
    }
    app.settings.rules = [...app.settings.rules];
  }

  void _menu(BuildContext context, BlRule r, Offset? at, {VoidCallback? edit}) {
    final s = app.settings, before = s.rules;
    showActions(context, at: at, [
      MenuAct.header(r.pattern),
      if (edit != null) MenuAct(tr('Edit…'), edit, icon: Icons.edit_outlined),
      MenuAct(tr('Duplicate'), () => s.editRules(before, [...before, r.copy()]), icon: Icons.control_point_duplicate),
      const MenuAct.divider(),
      for (final a in BlAction.values)
        MenuAct(actionLabels[a]!, () => s.editRules(before, [for (final x in before) x == r ? (x.copy()..action = a) : x]), icon: actionIcons[a], checked: r.action == a),
      const MenuAct.divider(),
      MenuAct(tr('Delete'), () => _remove([r], before), icon: Icons.delete_outline, danger: true),
    ]);
  }

  /// [from]: the rules when a menu opened, which [gone] are of.
  void _remove(List<BlRule> gone, [List<BlRule>? from]) {
    final before = from ?? app.settings.rules, left = [for (final r in before) if (!gone.contains(r)) r];
    app.settings.editRules(before, left);
    toast(context, plural(gone.length, 'Rule deleted', '{n} rules deleted'), undo: () => app.settings.editRules(left, before));
  }

  Widget _listControls(BuildContext context, String n) {
    final s = app.settings, off = s.disabledLists;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(off.contains(n) ? tr('List off') : tr('List on'), style: TextStyle(color: Palette(context).muted)),
      AppSwitch(label: tr('Use list {name}', {'name': n}), value: !off.contains(n), onChanged: (v) => s.disabledLists = v ? ({...off}..remove(n)) : {...off, n}),
      MenuButton(Icons.more_horiz, tr('List options'), () => [
            MenuAct(tr('Rename list…'), () => _renameList(n), icon: Icons.edit_outlined),
            MenuAct(tr('Delete list'), () => _remove([for (final r in s.rules) if (r.list == n) r]), icon: Icons.delete_outline, danger: true),
          ]),
    ]);
  }

  Widget _rule(BuildContext context, BlRule r) {
    final p = Palette(context), s = app.settings;
    final bad = r.problem != null;
    final parts = [
      ruleChecks(r),
      if (r.caseSensitive) tr('case sensitive'),
      r.sources.isEmpty ? tr('all sites') : r.sources.map(ruleSourceName).join(', '),
    ];
    final small = Theme.of(context).textTheme.bodySmall;
    void menu(Offset? at) => _menu(context, r, at, edit: () => editRule(context, r, existing: r));
    return InkWell(
      onTap: () => editRule(context, r, existing: r),
      onLongPress: () => menu(null),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      child: Opacity(
        opacity: r.enabled ? 1 : .5,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: KeepWords(
            // What it checks and where, on a line each; a problem or a list of sites is as long as it is.
            need: [for (final t in r.sources.length > 1 ? parts.take(parts.length - 1) : parts) measureText(context, '$t  ·', small, maxLines: 1).width].reduce(math.max),
            lead: Padding(
                padding: const EdgeInsetsDirectional.only(end: 14),
                child: Icon(bad ? Icons.error_outline : actionIcons[r.action], size: 20, color: bad ? p.s.error : p.s.primary)),
            main: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.pattern, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(bad ? r.problem! : parts.join('  ·  '), maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: small?.copyWith(color: bad ? p.s.error : p.muted)),
            ]),
            side: Row(mainAxisSize: MainAxisSize.min, children: [
              if (MediaQuery.sizeOf(context).width > 560) SizedBox(width: 100, child: Text(actionLabels[r.action]!, style: TextStyle(color: p.muted))),
              AppSwitch(
                label: tr('Use rule {rule}', {'rule': r.pattern}),
                value: r.enabled,
                onChanged: (v) {
                  r.enabled = v;
                  s.rules = [...s.rules];
                },
              ),
              IconButton(icon: const Icon(Icons.delete_outline, size: 20), tooltip: tr('Delete'), onPressed: () => _remove([r])),
            ]),
          ),
        ),
      ),
    );
  }

  /// The page on a computer: the rules as a table, with the picked one's editor beside it.
  Widget _desktop(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.shelf, _table]),
        builder: (context, _) => LayoutBuilder(builder: (context, page) {
          final s = app.settings, rules = s.rules, wide = Beside.fits(page.maxWidth);
          final beside = wide && (_table.adding || _table.list(filter));
          final own = beside ? page.maxWidth - Beside.panelOf(page.maxWidth) : page.maxWidth;
          final text = Theme.of(context).textTheme, count = rules.isEmpty ? '' : plural(rules.length, '1 rule', '{n} rules');
          double wideOf(String t, TextStyle? style) => measureText(context, t, style, maxLines: 1).width;
          final hint = tr('Quick add: {example}', {'example': 'artist=name'});
          final quickWidth = wideOf(hint, text.bodyLarge) + 110, searchable = rules.length > 8;
          final rest = 24 + wideOf(tr('Filters'), text.titleLarge) + wideOf(count, text.bodyMedium) + 24 + 48 + wideOf(tr('New rule'), text.labelLarge) + 100;
          final inBar = own >= rest + quickWidth + (searchable ? 160 + Gaps.min : 0);
          Widget action() => MenuButton(actionIcons[quickAction]!, tr('What the quick rule does: {action}', {'action': actionLabels[quickAction]}), () => [
                MenuAct.header(tr('What the quick rule does')),
                for (final a in BlAction.values)
                  MenuAct(actionLabels[a]!, () => setState(() => quickAction = a), icon: actionIcons[a], checked: a == quickAction),
              ]);
          final add = SizedBox(
            width: quickWidth,
            child: TextField(
              controller: quick,
              onSubmitted: (_) => _quickAdd(),
              decoration: InputDecoration(
                hintText: hint,
                prefixIcon: action(),
                suffixIcon: IconButton(tooltip: tr('Add'), icon: const Icon(Icons.add, size: 18), onPressed: _quickAdd),
              ),
            ),
          );
          final search = SearchBox(tr('Filter rules'), controller: _search, width: inBar ? 160 : 220, onChanged: (v) => setState(() => filter = v));
          return Beside(
            follow: _table.pick,
            shown: (_) => null,
            on: beside,
            instead: beside ? RulePanel(_table) : null,
            child: Pane(
              title: tr('Filters'),
              subtitle: count.isEmpty ? null : count,
              actions: [
                if (inBar) ...[if (searchable) ...[SizedBox(width: 160, child: search), const SizedBox(width: Gaps.min)], add, const SizedBox(width: Gaps.min)],
                MenuButton(Icons.import_export, tr('Import and export'), _more),
              ],
              fab: PaneButton(Icons.add, tr('New rule'), wide ? _table.startNew : () => editRule(context, BlRule())),
              toolbar: inBar ? null : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [add, if (searchable) search]),
              body: RulesTable(
                _table,
                filter: filter,
                above: Section(children: [for (final o in options) if (o.key == 'bl.enabled' || o.key.startsWith('bl.adult')) OptTile(o, key: ValueKey(o.key))]),
                beside: beside,
                listControls: (n) => _listControls(context, n),
                onMenu: (r, at) => _menu(context, r, at, edit: wide ? null : () => editRule(context, r, existing: r)),
                onRemove: _remove,
              ),
            ),
          );
        }),
      );

  @override
  Widget build(BuildContext context) => isDesktop(context) ? _desktop(context) : _touch(context);

  Widget _touch(BuildContext context) => ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) {
          final s = app.settings, rules = s.rules;
          final f = filter.toLowerCase();
          final names = {for (final r in rules) r.list}.toList()..sort();
          return Pane(
            title: tr('Filters'),
            subtitle: rules.isEmpty ? null : s.b('bl.enabled') ? plural(rules.length, '1 rule', '{n} rules') : tr('Filtering is off'),
            actions: [
              Tooltip(message: tr('Use my filters'), child: AppSwitch(label: tr('Use my filters'), value: s.b('bl.enabled'), onChanged: (v) => s.set('bl.enabled', v))),
              MenuButton(Icons.import_export, tr('Import and export'), _more, label: tr('Import / export')),
            ],
            fab: PaneButton(Icons.add, tr('New rule'), () => editRule(context, BlRule())),
            toolbar: Column(children: [
                    TextField(
                      controller: quick,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _quickAdd(),
                      decoration: InputDecoration(
                        hintText: 'tag, artist=name, *wildcard*',
                        hintMaxLines: 2,
                        prefixIcon: MenuButton(actionIcons[quickAction]!, tr('What the quick rule does: {action}', {'action': actionLabels[quickAction]}), () => [
                              MenuAct.header(tr('What the quick rule does')),
                              for (final a in BlAction.values)
                                MenuAct(actionLabels[a]!, () => setState(() => quickAction = a), icon: actionIcons[a], checked: a == quickAction),
                            ]),
                        suffixIcon: IconButton(tooltip: tr('Add'), icon: const Icon(Icons.add), onPressed: _quickAdd),
                      ),
                    ),
                    if (rules.length > 8)
                      Padding(padding: const EdgeInsets.only(top: 8), child: SearchBox(tr('Filter rules'), onChanged: (v) => setState(() => filter = v))),
                  ]),
            body: SingleChildScrollView(
                padding: withBarRoom(context, const EdgeInsets.fromLTRB(12, 20, 12, 90)),
                child: Align(
                  alignment: columnAlign(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 980),
                    child: Column(children: [
                      Section(children: [for (final o in options) if (o.key.startsWith('bl.adult')) OptTile(o, key: ValueKey(o.key))]),
                      if (rules.isEmpty) EmptyState(Icons.filter_alt_off_outlined, tr('No rules')),
                      for (final n in names)
                        Section(
                          title: '$n (${rules.where((r) => r.list == n).length})',
                          trailing: _listControls(context, n),
                          children: [for (final r in rules.where((r) => r.list == n && r.pattern.toLowerCase().contains(f))) _rule(context, r)],
                        ),
                    ]),
                  ),
                ),
              ),
          );
        },
      );
}

/// As a list of their own, which the user can edit, turn off or delete like any other.
Future<void> importAccountBlacklist(BuildContext context, Source s) async {
  try {
    final tags = await s.accountBlacklist();
    if (!context.mounted) return;
    final have = app.settings.rules.map((r) => r.pattern).toSet();
    final r = [for (final t in tags) if (!have.contains(t.key)) BlRule(pattern: t.key, list: '${s.name} account')];
    app.settings.rules = [...app.settings.rules, ...r];
    toast(context, r.isEmpty ? tr('Nothing new on your {site} account', {'site': s.name}) : plural(r.length, '1 rule added to Filters', '{n} rules added to Filters'));
  } catch (e) {
    if (context.mounted) toast(context, '$e');
  }
}
