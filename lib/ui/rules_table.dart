import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/fold.dart';
import '../core/l10n.dart';
import 'beside.dart';
import 'kit/kit.dart';
import 'rule_editor.dart';
import 'tokens.dart';
import 'widgets.dart' show EmptyState;

/// Which rule a computer's Filters page shows beside the table, which are selected, and what was
/// changed in them but not saved. A rule goes by what it says, so it's the same one after others
/// come and go.
class RuleTableState extends ChangeNotifier {
  RuleTableState({required this.remove});
  final void Function(List<BlRule>) remove;
  final pick = Pick();
  final selection = Selection();
  final _drafts = <String, BlRule>{};
  BlRule? _new;
  var _round = 0;

  List<BlRule>? _of;
  var _keys = <String>[];

  /// Each rule's key, in the order of the settings' rules.
  List<String> get keys {
    final rules = app.settings.rules;
    if (identical(_of, rules)) return _keys;
    final before = _keys;
    _of = rules;
    _keys = keysOf(rules);
    // As many as before: a rule that now says something else is still the one in its place.
    if (before.length == _keys.length) {
      for (final (i, was) in before.indexed) {
        if (was == _keys[i]) continue;
        if (_drafts.remove(was) case final d? when _said(d) != _saidBy(was)) _drafts[_keys[i]] = d;
        if (pick.key == was) pick.follow(_keys[i], '');
      }
    }
    return _keys;
  }

  static List<String> keysOf(List<BlRule> rules) {
    final seen = <String, int>{};
    return [
      for (final r in rules)
        () {
          final said = _said(r), n = seen[said] = (seen[said] ?? 0) + 1;
          return '$said#$n';
        }(),
    ];
  }

  /// The rules with [filter] in them, by list; false when there are none.
  bool list(String filter) {
    final shown = rows(filter);
    selection.list([for (final (_, key) in shown) key]);
    _drafts.removeWhere((k, _) => !keys.contains(k));
    return pick.of([for (final (_, key) in shown) key], (k) => k) != null;
  }

  List<(BlRule, String)> rows(String filter) {
    final rules = app.settings.rules, f = fold(filter), lists = {for (final r in rules) r.list}.toList()..sort();
    return [
      for (final l in lists)
        for (final (i, r) in rules.indexed)
          if (r.list == l && fold(r.pattern).contains(f)) (r, keys[i]),
    ];
  }

  bool get adding => _new != null;

  void startNew() {
    // The pattern only takes the keyboard when nothing on the page has it.
    FocusManager.instance.primaryFocus?.unfocus();
    _new = BlRule();
    _round++;
    notifyListeners();
  }

  void stopNew() {
    _new = null;
    notifyListeners();
  }

  void show(String key) {
    if (adding) stopNew();
    pick.show(key);
  }

  BlRule? get _saved => switch (keys.indexOf(pick.key ?? '')) { < 0 => null, final i => app.settings.rules[i] };

  /// What the editor changes: a copy, until it's saved.
  BlRule? get draft => _new ?? switch (_saved) { null => null, final r => _drafts[pick.key!] ??= r.copy() };

  /// Another for every rule, and for one whose changes were dropped.
  String get draftKey => adding ? 'new $_round' : '${pick.key} $_round';

  bool changed(String key) => switch (_drafts[key]) { null => false, final d => _said(d) != _saidBy(key) };
  static String _saidBy(String key) => key.substring(0, key.lastIndexOf('#'));
  static String _said(BlRule r) => jsonEncode(r.toJson()..remove('enabled'));

  void edited() => notifyListeners();

  void drop() {
    _drafts.remove(pick.key);
    _round++;
    notifyListeners();
  }

  void save() {
    final d = draft, rules = app.settings.rules;
    if (d == null || d.problem != null) return;
    final i = adding ? rules.length : keys.indexOf(pick.key!);
    // Its switch is in the table, and may have been used since.
    if (!adding) d.enabled = rules[i].enabled;
    final next = [...rules];
    adding ? next.add(d) : next[i] = d;
    _drafts.remove(pick.key);
    _new = null;
    final key = keysOf(next)[i];
    app.settings.rules = next;
    pick.show(key);
    notifyListeners();
  }

  void delete() {
    if (_saved case final r?) remove([r]);
  }

  int? _library;
  final _hits = <String, int>{};

  /// How many of the library's titles [r] is about, whether it's on or not.
  int hits(BlRule r, String key) {
    final titles = app.shelf.entries, now = Object.hashAll(titles.keys);
    if (_library != now) _hits.clear();
    _library = now;
    return _hits[key] ??= () {
      final on = r.copy()..enabled = true;
      return titles.values.where((t) => on.matches(t.gallery)).length;
    }();
  }

  @override
  void dispose() {
    pick.dispose();
    selection.dispose();
    super.dispose();
  }
}

class RulesTable extends StatelessWidget {
  const RulesTable(this.state, {super.key, required this.filter, required this.above, required this.beside, required this.listControls, required this.onMenu, required this.onRemove});
  final RuleTableState state;
  final String filter;

  /// Scrolls away over the table.
  final Widget above;

  /// Whether a click shows a rule beside the table; else it opens the editor.
  final bool beside;
  final Widget Function(String list) listControls;
  final void Function(BlRule, Offset at) onMenu;
  final void Function(List<BlRule>) onRemove;

  static List<ListColumn> get _columns => [
        const ListColumn('', width: 52),
        ListColumn(tr('Checks'), width: 160),
        ListColumn(tr('Pattern')),
        ListColumn(tr('Does'), width: 150),
        ListColumn(tr('Only on'), width: 130, from: 740),
        ListColumn(tr('In library'), width: 120, from: 880),
      ];

  List<Widget> _actions(BuildContext context) {
    final rules = app.settings.rules, keys = state.keys;
    final picked = [for (final (i, r) in rules.indexed) if (state.selection.keys.contains(keys[i])) r];
    void use(bool on) {
      for (final r in picked) {
        r.enabled = on;
      }
      app.settings.rules = [...rules];
    }

    return [
      BarAction(Icons.toggle_on_outlined, tr('Turn on'), () => use(true)),
      BarAction(Icons.toggle_off_outlined, tr('Turn off'), () => use(false)),
      BarAction(Icons.delete_outline, tr('Delete'), () {
        state.selection.clear();
        onRemove(picked);
      }),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings, p = Palette(context), rules = s.rules, off = s.disabledLists, rows = state.rows(filter);
    if (!beside) state.selection.list([for (final (_, key) in rows) key]);
    final items = <Object>[];
    String? last;
    for (final row in rows) {
      if (row.$1.list != last) items.add(last = row.$1.list);
      items.add(row);
    }
    final height = ListColumns.height(context);
    return LayoutBuilder(builder: (context, box) {
      final table = ListColumns(_columns, box.maxWidth);
      return SelectionScope(
        selection: state.selection,
        actions: _actions,
        child: Builder(builder: (context) => CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
            sliver: SliverToBoxAdapter(
              child: Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 980), child: above)),
            ),
          ),
          if (rules.isEmpty)
            SliverToBoxAdapter(child: EmptyState(Icons.filter_alt_off_outlined, tr('No rules')))
          else if (rows.isEmpty)
            SliverToBoxAdapter(child: EmptyState(Icons.search_off, tr('Nothing found')))
          else ...[
            PinnedHeaderSliver(child: ColoredBox(color: p.page, child: table.head(context))),
            SliverPadding(
              padding: withBarRoom(context, const EdgeInsets.fromLTRB(24, 0, 24, 16)),
              sliver: SliverFixedExtentList.builder(
                itemExtent: height,
                itemCount: items.length,
                itemBuilder: (context, i) => switch (items[i]) {
                  final String list => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(children: [
                        Expanded(child: Row(children: [
                          Flexible(child: TitleText(list, maxLines: 1, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                          const SizedBox(width: Gaps.min),
                          Text('${rules.where((r) => r.list == list).length}', style: TextStyle(color: p.muted)),
                        ])),
                        listControls(list),
                      ]),
                    ),
                  (final BlRule r, final String key) => _RuleRow(
                      key: ValueKey(key),
                      state: state,
                      id: key,
                      dim: !r.enabled || off.contains(r.list) || !s.b('bl.enabled'),
                      onOpen: () => beside ? state.show(key) : editRule(context, r, existing: r),
                      beside: beside,
                      onMenu: (at) => onMenu(r, at),
                      child: table.row(_cells(context, r, key)),
                    ),
                  _ => const SizedBox(),
                },
              ),
            ),
          ],
        ])),
      );
    });
  }

  List<Widget?> _cells(BuildContext context, BlRule r, String key) {
    final p = Palette(context), style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: p.muted), bad = r.problem;
    final where = r.sources.isEmpty ? tr('Everywhere') : r.sources.map(ruleSourceName).join(', ');
    return [
      AppSwitch(
        label: tr('Use rule {rule}', {'rule': r.pattern}),
        value: r.enabled,
        onChanged: (v) {
          r.enabled = v;
          app.settings.rules = [...app.settings.rules];
        },
      ),
      ListColumns.cell(ruleChecks(r), muted),
      Row(children: [
        Flexible(child: TitleText(r.pattern, maxLines: 1, style: style?.copyWith(fontWeight: FontWeight.w600))),
        if (state.changed(key))
          Padding(padding: const EdgeInsets.only(left: Gaps.min), child: Tooltip(message: tr('Not saved'), child: Icon(Icons.edit, size: 14, color: p.s.primary))),
      ]),
      Tooltip(
        message: bad ?? '',
        child: Row(children: [
          Icon(bad == null ? actionIcons[r.action] : Icons.error_outline, size: 18, color: bad == null ? p.s.primary : p.s.error),
          const SizedBox(width: Gaps.min),
          Flexible(child: ListColumns.cell(actionLabels[r.action]!, style)),
        ]),
      ),
      Tooltip(message: r.sources.length > 1 ? where : '', child: TitleText(where, maxLines: 1, style: muted)),
      ListColumns.cell(switch (state.hits(r, key)) { 0 => '', final n => plural(n, '1 title', '{n} titles') }, muted),
    ];
  }
}

class _RuleRow extends StatefulWidget {
  const _RuleRow({super.key, required this.state, required this.id, required this.dim, required this.beside, required this.onOpen, required this.onMenu, required this.child});
  final RuleTableState state;
  final String id;
  final bool dim, beside;
  final VoidCallback onOpen;
  final void Function(Offset at) onMenu;
  final Widget child;
  @override
  State<_RuleRow> createState() => _RuleRowState();
}

class _RuleRowState extends State<_RuleRow> {
  final _node = FocusNode();
  var _hover = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([widget.state.pick, widget.state.selection, _node]),
        builder: (context, _) {
          final state = widget.state, sel = state.selection, picked = widget.beside && !state.adding && state.pick.key == widget.id;
          final (color, side) = ListColumns.look(context,
              selected: sel.keys.contains(widget.id), picked: picked && !sel.active, focused: _node.hasPrimaryFocus, selecting: sel.active, hover: _hover);
          return Material(
            color: color,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm), side: side),
            child: Semantics(
              selected: picked || sel.keys.contains(widget.id),
              child: InkWell(
                focusNode: _node,
                onTap: () {
                  if (sel.click(widget.id, shown: widget.beside && !state.adding ? state.pick.key : null)) return;
                  _node.requestFocus();
                  widget.onOpen();
                },
                onSecondaryTapUp: (d) => widget.onMenu(d.globalPosition),
                onHover: (h) => setState(() => _hover = h),
                child: Opacity(opacity: widget.dim ? .5 : 1, child: widget.child),
              ),
            ),
          );
        },
      );
}

/// The picked rule's editor, or a new one's.
class RulePanel extends StatelessWidget {
  const RulePanel(this.state, {super.key});
  final RuleTableState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([state, state.pick]),
        builder: (context, _) {
          final p = Palette(context), r = state.draft;
          if (r == null) return const SizedBox();
          final changed = !state.adding && state.changed(state.pick.key!);
          return Material(
            type: MaterialType.transparency,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
                child: SizedBox(
                  height: 40,
                  child: Row(children: [
                    Expanded(child: Text(state.adding ? tr('New rule') : tr('Filter rule'), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                    if (changed) IconButton(tooltip: tr('Discard changes'), icon: const Icon(Icons.undo, size: 20), onPressed: state.drop),
                  ]),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey(state.draftKey),
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: RuleFields(r, onChanged: state.edited),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Row(children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 42), backgroundColor: p.s.onSurface.withValues(alpha: .1), foregroundColor: p.s.onSurface),
                      onPressed: state.adding ? state.stopNew : state.delete,
                      child: SlotLabel(state.adding ? tr('Cancel') : tr('Delete'), maxLines: 1),
                    ),
                  ),
                  const SizedBox(width: Gaps.min),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
                      onPressed: r.problem != null || !state.adding && !changed ? null : state.save,
                      child: SlotLabel(tr('Save'), maxLines: 1),
                    ),
                  ),
                ]),
              ),
            ]),
          );
        },
      );
}
