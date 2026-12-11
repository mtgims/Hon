import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/l10n.dart';
import '../sources/source.dart';
import 'desktop.dart';
import 'tokens.dart';
import 'widgets.dart';

Map<BlAction, String> get _actionLabels => {
  BlAction.hide: tr('Hide'), BlAction.blur: tr('Blur'), BlAction.dim: tr('Dim'), BlAction.allow: tr('Always allow'),
};
const _actionIcons = {
  BlAction.hide: Icons.visibility_off, BlAction.blur: Icons.blur_on, BlAction.dim: Icons.opacity, BlAction.allow: Icons.verified,
};

/// Replaces [existing] when given.
Future<void> editRule(BuildContext context, BlRule rule, {BlRule? existing}) async {
  final r = await showDialog<BlRule>(context: context, animationStyle: Motion.popup, builder: (_) => RuleEditor(rule.copy()));
  if (r == null) return;
  final l = [...app.settings.rules];
  final i = existing == null ? -1 : l.indexOf(existing);
  i < 0 ? l.add(r) : l[i] = r;
  app.settings.rules = l;
}

String _cap(String s) => '${s[0].toUpperCase()}${s.substring(1)}';

class RuleEditor extends StatefulWidget {
  final BlRule rule;
  const RuleEditor(this.rule, {super.key});
  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  BlRule get r => widget.rule;

  @override
  Widget build(BuildContext context) {
    final numeric = numericFields.contains(r.field);
    final problem = r.problem;
    return AlertDialog(
      title: Text(tr('Filter rule')),
      content: SizedBox(
        width: 520,
        // Top padding for the first row's labels, which sit above their fields and got cut off once
        // the editor scrolled (with the keyboard open).
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            LayoutBuilder(builder: (context, box) {
              // Side by side when both fit, else as wide as the fields below.
              final w = box.maxWidth < 412 ? box.maxWidth : 200.0;
              // Not DropdownMenu: this one's list is a route, so Back closes the list rather than the editor.
              return Wrap(spacing: Gaps.wide, runSpacing: Gaps.wide, children: [
                SizedBox(
                  width: w,
                  child: DropdownButtonFormField<BlField>(
                    initialValue: r.field,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: tr('What to check')),
                    onChanged: (v) => setState(() => r.field = v ?? r.field),
                    items: [for (final f in BlField.values) DropdownMenuItem(value: f, child: Text(_cap(f.name)))],
                  ),
                ),
                if (!numeric)
                  SizedBox(
                    width: w,
                    child: DropdownButtonFormField<BlMatch>(
                      initialValue: r.match,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: tr('How')),
                      onChanged: (v) => setState(() => r.match = v ?? r.match),
                      items: [for (final m in BlMatch.values) DropdownMenuItem(value: m, child: Text(_cap(m.name)))],
                    ),
                  ),
              ]);
            }),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: r.pattern,
              autofocus: r.pattern.isEmpty,
              decoration: InputDecoration(
                labelText: tr('Pattern'),
                errorText: r.pattern.isEmpty ? null : problem,
                helperMaxLines: 6,
                helperText: numeric
                    ? 'e.g. <5 or >=200'
                    : r.field == BlField.tag
                        ? tr('“name” matches any namespace, “namespace:name” only that one')
                        : r.match == BlMatch.wildcard ? tr('* = anything, ? = one character') : null,
              ),
              onChanged: (v) => setState(() => r.pattern = v),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
              for (final a in BlAction.values)
                ChoiceChip(
                  avatar: Icon(_actionIcons[a], size: 16),
                  label: Text(_actionLabels[a]!),
                  selected: r.action == a,
                  onSelected: (_) => setState(() => r.action = a),
                ),
            ]),
            if (app.sources.isNotEmpty || r.sources.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(tr('Only on (none selected = everywhere)')),
              const SizedBox(height: 6),
              Wrap(spacing: Gaps.min, children: [
                for (final id in {...app.sources.keys, ...r.sources})
                  FilterChip(
                    label: Text(app.sources[id]?.name ?? id),
                    selected: r.sources.contains(id),
                    onSelected: (on) => setState(() => on ? r.sources.add(id) : r.sources.remove(id)),
                  ),
              ]),
            ],
            const SizedBox(height: 12),
            TextFormField(initialValue: r.list, decoration: InputDecoration(labelText: tr('List')), onChanged: (v) => r.list = v.trim().isEmpty ? tr('Default') : v.trim()),
            if (!numeric)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Case sensitive')),
                value: r.caseSensitive,
                onChanged: (v) => setState(() => r.caseSensitive = v),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(onPressed: problem != null ? null : () => Navigator.pop(context, r), child: Text(tr('Save'))),
      ],
    );
  }
}

class BlacklistScreen extends StatefulWidget {
  const BlacklistScreen({super.key});
  @override
  State<BlacklistScreen> createState() => _BlacklistScreenState();
}

class _BlacklistScreenState extends State<BlacklistScreen> {
  String filter = '';
  final quick = TextEditingController();
  BlAction quickAction = BlAction.hide;

  @override
  void dispose() {
    quick.dispose();
    super.dispose();
  }

  void _add(List<BlRule> r) {
    app.settings.rules = [...app.settings.rules, ...r];
    toast(context, '${r.length} ${r.length == 1 ? 'rule' : 'rules'} added');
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
    final f = await openFile();
    if (f == null) return;
    final s = await f.readAsString();
    if (mounted) _add(_parse(s));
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
              final p = await exportText('filters.json', _json);
              if (p != null && mounted) toast(context, tr('Saved to {path}', {'path': p}));
            }), icon: Icons.save_alt),
        MenuAct(tr('Copy all as JSON'), () async {
          await Clipboard.setData(ClipboardData(text: _json));
          if (mounted) toast(context, tr('Copied'));
        }, icon: Icons.copy),
        const MenuAct.divider(),
        MenuAct(tr('Delete all rules…'), () async {
          if (await confirm(context, tr('Delete every rule?'), tr('All your lists will be empty.'), ok: tr('Delete'), danger: true)) app.settings.rules = [];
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

  void _remove(List<BlRule> gone) {
    final before = app.settings.rules;
    app.settings.rules = [for (final r in before) if (!gone.contains(r)) r];
    toast(context, plural(gone.length, 'Rule deleted', '{n} rules deleted'), undo: () => app.settings.rules = before);
  }

  Widget _rule(BuildContext context, BlRule r) {
    final p = Palette(context), s = app.settings;
    final bad = r.problem != null;
    final sub = bad
        ? r.problem!
        : [
            r.field.name,
            numericFields.contains(r.field) ? 'number' : r.match.name,
            if (r.caseSensitive) tr('case sensitive'),
            r.sources.isEmpty ? tr('all sites') : r.sources.map((x) => app.sources[x]?.name ?? x).join(', '),
          ].join('  ·  ');
    void menu(Offset? at) => showActions(context, at: at, [
          MenuAct.header(r.pattern),
          MenuAct(tr('Edit…'), () => editRule(context, r, existing: r), icon: Icons.edit_outlined),
          MenuAct(tr('Duplicate'), () => s.rules = [...s.rules, r.copy()], icon: Icons.copy),
          const MenuAct.divider(),
          for (final a in BlAction.values)
            MenuAct(_actionLabels[a]!, () {
              r.action = a;
              s.rules = [...s.rules];
            }, icon: _actionIcons[a], checked: r.action == a),
          const MenuAct.divider(),
          MenuAct(tr('Delete'), () => _remove([r]), icon: Icons.delete_outline, danger: true),
        ]);
    return InkWell(
      onTap: () => editRule(context, r, existing: r),
      onLongPress: isDesktop(context) ? null : () => menu(null),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      child: Opacity(
        opacity: r.enabled ? 1 : .5,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            Icon(bad ? Icons.error_outline : _actionIcons[r.action], size: 20, color: bad ? p.s.error : p.s.primary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r.pattern, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: bad ? p.s.error : p.muted)),
              ]),
            ),
            if (MediaQuery.sizeOf(context).width > 560) SizedBox(width: 100, child: Text(_actionLabels[r.action]!, style: TextStyle(color: p.muted))),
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
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) {
          final s = app.settings, rules = s.rules, off = s.disabledLists;
          final f = filter.toLowerCase();
          final names = {for (final r in rules) r.list}.toList()..sort();
          return Pane(
            title: tr('Filters'),
            subtitle: rules.isEmpty ? null : s.b('bl.enabled') ? '${rules.length} ${rules.length == 1 ? 'rule' : 'rules'}' : 'Filtering is off',
            actions: [
              if (isDesktop(context)) Text(tr('Filtering'), style: TextStyle(color: Palette(context).muted)),
              Tooltip(message: tr('Use my filters'), child: AppSwitch(label: tr('Use my filters'), value: s.b('bl.enabled'), onChanged: (v) => s.set('bl.enabled', v))),
              MenuButton(Icons.import_export, tr('Import and export'), _more, label: tr('Import / export')),
            ],
            fab: PaneButton(Icons.add, tr('New rule'), () => editRule(context, BlRule())),
            toolbar: !isDesktop(context)
                ? Column(children: [
                    TextField(
                      controller: quick,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _quickAdd(),
                      decoration: InputDecoration(
                        hintText: 'tag, artist=name, *wildcard*',
                        hintMaxLines: 2,
                        prefixIcon: MenuButton(_actionIcons[quickAction]!, tr('What the quick rule does: {action}', {'action': _actionLabels[quickAction]}), () => [
                              MenuAct.header(tr('What the quick rule does')),
                              for (final a in BlAction.values)
                                MenuAct(_actionLabels[a]!, () => setState(() => quickAction = a), icon: _actionIcons[a], checked: a == quickAction),
                            ]),
                        suffixIcon: IconButton(tooltip: tr('Add'), icon: const Icon(Icons.add), onPressed: _quickAdd),
                      ),
                    ),
                    if (rules.length > 8)
                      Padding(padding: const EdgeInsets.only(top: 8), child: SearchBox(tr('Filter rules'), onChanged: (v) => setState(() => filter = v))),
                  ])
                : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, crossAxisAlignment: WrapCrossAlignment.center, children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: TextField(
                  controller: quick,
                  decoration: InputDecoration(hintText: tr('Quick add: tag, artist=name, *wildcard*'), prefixIcon: Icon(Icons.add, size: 18)),
                  onSubmitted: (_) => _quickAdd(),
                ),
              ),
              MenuButton(_actionIcons[quickAction]!, tr('What the quick rule does'), label: _actionLabels[quickAction], () => [
                    for (final a in BlAction.values)
                      MenuAct(_actionLabels[a]!, () => setState(() => quickAction = a), icon: _actionIcons[a], checked: a == quickAction),
                  ]),
              OutlinedButton(onPressed: _quickAdd, child: Text(tr('Add'))),
              if (rules.length > 8) SearchBox(tr('Filter rules'), width: 220, onChanged: (v) => setState(() => filter = v)),
            ]),
            body: rules.isEmpty
                ? EmptyState(Icons.filter_alt_off_outlined,
                    tr('No rules'))
                : SingleChildScrollView(
                    padding: withBarRoom(context, EdgeInsets.fromLTRB(isDesktop(context) ? 24 : 12, 20, isDesktop(context) ? 24 : 12, 90)),
                    child: Align(
                      alignment: columnAlign(context),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 980),
                        child: Column(children: [
                          for (final n in names)
                            Section(
                              title: '$n (${rules.where((r) => r.list == n).length})',
                              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                Text(off.contains(n) ? tr('List off') : tr('List on'), style: TextStyle(color: Palette(context).muted)),
                                AppSwitch(label: tr('Use list {name}', {'name': n}), value: !off.contains(n), onChanged: (v) => s.disabledLists = v ? ({...off}..remove(n)) : {...off, n}),
                                MenuButton(Icons.more_horiz, tr('List options'), () => [
                                      MenuAct(tr('Rename list…'), () => _renameList(n), icon: Icons.edit_outlined),
                                      MenuAct(tr('Delete list'), () => _remove([for (final r in rules) if (r.list == n) r]), icon: Icons.delete_outline, danger: true),
                                    ]),
                              ]),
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

/// Native save dialog on desktop, else next to the library.
Future<String?> exportText(String name, String text) async {
  if (Platform.isAndroid || Platform.isIOS) {
    final f = File('${app.root}/$name');
    await f.parent.create(recursive: true);
    await f.writeAsString(text);
    return f.path;
  }
  final loc = await getSaveLocation(suggestedName: name);
  if (loc == null) return null;
  await File(loc.path).writeAsString(text);
  return loc.path;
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
