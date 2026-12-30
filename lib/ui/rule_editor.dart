import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/catalogue.dart' show catalogueSource;
import '../core/l10n.dart';
import 'tokens.dart';

Map<BlAction, String> get actionLabels => {
  BlAction.hide: tr('Hide'), BlAction.blur: tr('Blur'), BlAction.dim: tr('Dim'), BlAction.allow: tr('Always allow'),
};
const actionIcons = {
  BlAction.hide: Icons.visibility_off, BlAction.blur: Icons.blur_on, BlAction.dim: Icons.opacity, BlAction.allow: Icons.verified,
};

Map<BlField, String> get fieldLabels => {
  BlField.tag: tr('Tag'), BlField.title: tr('Title'), BlField.uploader: tr('Uploader'), BlField.category: tr('Category'),
  BlField.language: tr('Language'), BlField.artist: tr('Artist'), BlField.group: tr('Group'), BlField.parody: tr('Parody'),
  BlField.character: tr('Character'), BlField.pages: tr('Pages'), BlField.rating: tr('Rating'), BlField.favorites: tr('Favorites'),
  BlField.id: 'ID',
};

Map<BlMatch, String> get matchLabels => {
  BlMatch.exact: tr('Exact'), BlMatch.contains: tr('Contains'), BlMatch.wildcard: tr('Wildcard'), BlMatch.regex: tr('Regex'),
};

/// What a rule looks at and how, before its pattern: “Tag is”.
String ruleChecks(BlRule r) {
  final what = {'what': fieldLabels[r.field]};
  if (numericFields.contains(r.field)) return fieldLabels[r.field]!;
  return switch (r.match) {
    BlMatch.exact => tr('{what} is', what),
    BlMatch.contains => tr('{what} contains', what),
    BlMatch.wildcard || BlMatch.regex => tr('{what} matches', what),
  };
}

/// A rule's place: a source's name, or the catalogue.
String ruleSourceName(String id) => id == catalogueSource ? tr('Catalogue') : app.sources[id]?.name ?? id;

/// Replaces [existing] when given.
Future<void> editRule(BuildContext context, BlRule rule, {BlRule? existing}) async {
  final before = app.settings.rules;
  final r = await showDialog<BlRule>(context: context, animationStyle: Motion.popup, builder: (_) => RuleEditor(rule.copy()));
  if (r == null) return;
  final l = [...before];
  final i = existing == null ? -1 : l.indexOf(existing);
  i < 0 ? l.add(r) : l[i] = r;
  app.settings.editRules(before, l);
}

class RuleEditor extends StatefulWidget {
  final BlRule rule;
  const RuleEditor(this.rule, {super.key});
  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Filter rule')),
        content: SizedBox(
          width: 520,
          // Top padding for the first row's labels, which sit above their fields and got cut off once
          // the editor scrolled (with the keyboard open).
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 8),
            child: RuleFields(widget.rule, onChanged: () => setState(() {})),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: widget.rule.problem != null ? null : () => Navigator.pop(context, widget.rule), child: Text(tr('Save'))),
        ],
      );
}

/// Everything a rule has, changed in [rule] itself. Another rule needs another key.
class RuleFields extends StatefulWidget {
  const RuleFields(this.rule, {super.key, required this.onChanged});
  final BlRule rule;
  final VoidCallback onChanged;
  @override
  State<RuleFields> createState() => _RuleFieldsState();
}

class _RuleFieldsState extends State<RuleFields> {
  BlRule get r => widget.rule;

  void _set(VoidCallback change) {
    setState(change);
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final numeric = numericFields.contains(r.field);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
                onChanged: (v) => _set(() => r.field = v ?? r.field),
                items: [for (final f in BlField.values) DropdownMenuItem(value: f, child: Text(fieldLabels[f]!))],
              ),
            ),
            if (!numeric)
              SizedBox(
                width: w,
                child: DropdownButtonFormField<BlMatch>(
                  initialValue: r.match,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: tr('How')),
                  onChanged: (v) => _set(() => r.match = v ?? r.match),
                  items: [for (final m in BlMatch.values) DropdownMenuItem(value: m, child: Text(matchLabels[m]!))],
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
            errorText: r.pattern.isEmpty ? null : r.problem,
            helperMaxLines: 6,
            helperText: numeric
                ? tr('e.g. {examples}', {'examples': '<5, >=200'})
                : r.field == BlField.tag
                    ? tr('“name” matches any namespace, “namespace:name” only that one')
                    : r.match == BlMatch.wildcard ? tr('* = anything, ? = one character') : null,
          ),
          onChanged: (v) => _set(() => r.pattern = v),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
          for (final a in BlAction.values)
            ChoiceChip(
              avatar: Icon(actionIcons[a], size: 16),
              label: Text(actionLabels[a]!),
              selected: r.action == a,
              onSelected: (_) => _set(() => r.action = a),
            ),
        ]),
        const SizedBox(height: 12),
        TextFormField(initialValue: r.list, decoration: InputDecoration(labelText: tr('List')), onChanged: (v) => _set(() => r.list = v.trim().isEmpty ? 'Default' : v.trim())),
        if (!numeric)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Case sensitive')),
            value: r.caseSensitive,
            onChanged: (v) => _set(() => r.caseSensitive = v),
          ),
        if (app.sources.isNotEmpty || r.sources.isNotEmpty || app.settings.b('catalogue.on')) ...[
          const SizedBox(height: 12),
          Text(tr('Only on (none selected = everywhere)')),
          const SizedBox(height: 6),
          Wrap(spacing: Gaps.min, children: [
            for (final id in {if (app.settings.b('catalogue.on')) catalogueSource, ...app.sources.keys, ...r.sources})
              FilterChip(
                label: Text(ruleSourceName(id)),
                selected: r.sources.contains(id),
                onSelected: (on) => _set(() => on ? r.sources.add(id) : r.sources.remove(id)),
              ),
          ]),
        ],
    ]);
  }
}
