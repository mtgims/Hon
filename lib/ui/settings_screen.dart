import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/fold.dart';
import '../core/mihon_undone.dart' show UndoneImport;
import '../core/app.dart';
import '../core/backup.dart' show BeforeRestore;
import '../core/query.dart';
import '../core/settings.dart';
import '../core/shelf.dart';
import '../core/l10n.dart';
import '../core/locale.dart';
import '../platform/pick_files.dart';
import '../platform/save_file.dart';
import 'about_screen.dart';
import 'backup_screen.dart';
import 'kit/kit.dart';
import 'extensions_screen.dart';
import 'day_table.dart' show dayLabel;
import 'library_folder.dart';
import 'mihon_screen.dart';
import 'search_screen.dart';
import 'shelf_ui.dart';
import 'shell.dart';
import 'sync_page.dart';
import 'tokens.dart';
import 'updates_screen.dart';
import 'widgets.dart';
import 'navigation.dart';


void openSettings(String category) {
  nav.settingsCategory.value = category;
  nav.keys['settings']!.currentState?.popUntil((r) => r.isFirst);
  // From inside Settings, go() would count as a second tap and return to the list.
  if (nav.current != 'settings') nav.go('settings');
}

class _Cat {
  /// Not shown; extra words Settings search finds it by.
  final String name, help;
  final IconData icon;
  final Widget Function()? page; // null = generated from the option table
  final String ui; // like Opt.ui

  /// A page that scrolls by itself, with the heading to show at its top.
  final Widget Function({Widget? heading})? list;
  const _Cat(this.name, this.icon, this.help, [this.page, this.ui = '']) : list = null;
  const _Cat.list(this.name, this.icon, this.help, Widget Function({Widget? heading}) this.list)
      : page = list,
        ui = '';
}

final _cats = <String, List<_Cat>>{
  trKey('Interface'): [
    _Cat(trKey('Appearance'), Icons.contrast, trKey('Theme, colors, fonts, sidebar')),
    _Cat(trKey('Cover grid'), Icons.grid_view, trKey('Covers, titles and badges')),
    _Cat(trKey('Title page'), Icons.web_stories_outlined, trKey('Cover, buttons and tags of one title')),
    _Cat(trKey('Reader'), Icons.auto_stories_outlined, trKey('Modes, fit, taps and mouse')),
    _Cat(trKey('Navigation'), Icons.menu_open, trKey('Order and visibility of sections'), NavPage.new),
    _Cat(trKey('Browse'), Icons.travel_explore, trKey('Order of sources')),
    _Cat(trKey('Feeds'), Icons.dynamic_feed_outlined, trKey('Lists and searches you keep'), TabsPage.new),
    _Cat(trKey('Library'), Icons.shelves, trKey('Categories and adding titles'), LibraryPage.new),
    _Cat(trKey('Shortcuts'), Icons.keyboard_outlined, trKey('Every key, rebindable'), KeysPage.new, 'desktop'),
  ],
  trKey('Content'): [
    _Cat.list(trKey('Extensions'), Icons.extension_outlined, trKey('Sites, repos and sign-ins'), ExtensionsPage.new),
    _Cat(trKey('Search'), Icons.search, trKey('Defaults and suggestions')),
    _Cat(trKey('Filter behavior'), Icons.rule, trKey('Where your rules apply')),
  ],
  trKey('System'): [
    _Cat(trKey('Privacy'), Icons.lock_outline, trKey('What the app remembers')),
    _Cat(trKey('Downloads'), Icons.download_outlined, trKey('Folder, format and naming')),
    _Cat(trKey('Network'), Icons.public, trKey('Proxy, limits and cache')),
    _Cat(trKey('Sync'), Icons.sync, trKey('Link your phone, tablet and computer'), SyncPage.new),
    _Cat(trKey('Backup and reset'), Icons.settings_backup_restore, trKey('Export, import, Mihon, reset'), BackupPage.new),
    _Cat(trKey('Hon updates'), Icons.system_update_alt, trKey('New versions of Hon'), UpdatesPage.new),
    _Cat(trKey('About'), Icons.info_outline, trKey("Version, what's new and licenses"), AboutPage.new),
  ],
};

/// Every settings page with its icon, `ui` as in [Opt.ui].
Iterable<({String name, IconData icon, String ui})> get settingsPages =>
    _cats.values.expand((c) => c).map((c) => (name: c.name, icon: c.icon, ui: c.ui));

/// Hides options that mean nothing on this system or build.
bool _applies(Opt o) => switch (o.group) {
      _ when o.key == 'ui.renderer' => Platform.isLinux,
      _ when const {'dl.nomedia', 'dl.background', 'upd.notify'}.contains(o.key) => Platform.isAndroid,
      'Hon updates' => app.updates.supported && updateOptApplies(o),
      _ => true,
    };

/// Plus the ones only known at run time.
Map<String, String> choicesOf(Opt o) {
  if (o.key != 'search.source') return o.choiceLabels;
  final v = app.settings.s(o.key);
  return {
    ...o.choiceLabels,
    if (app.sources.length > 1) allSources: tr('All sources'),
    for (final s in app.sources.values) s.id: s.name,
    if (!o.choices.containsKey(v) && !app.sources.containsKey(v)) v: tr('{name} (not installed)', {'name': v}),
  };
}

/// The first start asks for a language; a pick shows at once. Picking the system's own keeps
/// following the system. True when the user has Hon on another device to link with.
Future<bool> askLanguage(BuildContext context) async {
  final s = app.settings, system = systemLanguage();
  var picked = languages.containsKey(s.s('ui.language')) ? s.s('ui.language') : system;
  void pick(String l) {
    picked = l;
    s.set('ui.language', l == system ? 'system' : l);
  }

  pick(picked);
  final link = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    animationStyle: Motion.popup,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Text(tr('Language')),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final e in languages.entries)
            ListTile(
              title: Text(e.value),
              trailing: e.key == picked ? Icon(Icons.check, color: Palette(c).s.primary) : null,
              selected: e.key == picked,
              onTap: () => set(() => pick(e.key)),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('I use Hon on another device'))),
          FilledButton(onPressed: () => Navigator.pop(c), child: Text(tr('Continue'))),
        ],
      ),
    ),
  );
  s.languageAsked = true;
  return link ?? false;
}

/// A new install asks about adult content. Neither answer is picked beforehand.
Future<void> askAdult(BuildContext context) async {
  final s = app.settings;
  String? picked;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    animationStyle: Motion.popup,
    builder: (_) => PopScope(
      canPop: false,
      child: StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(tr('Adult content')),
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (value, label, help) in [
              ('show', tr('Show'), ''),
              ('hide', tr('Hide'), tr("Titles a site doesn't mark as adult still show")),
            ])
              ListTile(
                title: Text(label),
                subtitle: help.isEmpty ? null : Text(help),
                trailing: value == picked ? Icon(Icons.check, color: Palette(c).s.primary) : const SizedBox(width: 24),
                selected: value == picked,
                onTap: () => set(() => picked = value),
              ),
          ]),
          actions: [FilledButton(onPressed: picked == null ? null : () => Navigator.pop(c), child: Text(tr('Continue')))],
        ),
      ),
    ),
  );
  if (picked == null) return;
  s.set('bl.adult', picked);
  s.adultAsked = true;
}

/// Value, control and reset button.
class OptTile extends StatelessWidget {
  final Opt o;
  const OptTile(this.o, {super.key});

  @override
  Widget build(BuildContext context) => o.key == 'dl.dir' && app.folder.storage != null
      ? const LibraryFolderRow()
      : Watch(on: [for (final k in [o.key, 'net.drawn', 'ui.layout', 'ui.style']) app.settings.part(k)], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final s = app.settings, desk = isDesktop(context);
    if (!desk) return _touch(context);
    final reset = s.isDefault(o.key)
        ? null
        : IconButton(icon: const Icon(Icons.undo, size: 17), padding: EdgeInsets.zero, tooltip: tr('Reset to default'), onPressed: () => s.set(o.key, null));
    Widget row(Widget control, {VoidCallback? onTap, bool wide = false, String? help}) => FieldRow(
          title: o.label,
          small: !wide,
          help: help ?? o.hint,
          onTap: onTap,
          wide: wide,
          reset: wide ? (reset,) : null,
          control: wide ? control : Row(mainAxisSize: MainAxisSize.min, children: [SizedBox(width: 34, child: reset), control]),
        );
    switch (o.type) {
      case SType.toggle:
        return row(AppSwitch(value: s.b(o.key), onChanged: (v) => s.set(o.key, v)), onTap: () => s.set(o.key, !s.b(o.key)));
      case SType.slider:
        final v = sliderValue(context, o);
        final label = v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);
        return row(
          wide: true,
          Row(children: [
            Expanded(
                child: OptSlider(o)),
            SizedBox(
              width: 56,
              child: Tooltip(
                message: tr('Type a value ({min} to {max})', {'min': o.min.toStringAsFixed(o.min == o.min.roundToDouble() ? 0 : 2), 'max': o.max.toStringAsFixed(o.max == o.max.roundToDouble() ? 0 : 2)}),
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () async {
                    final t = await promptText(context, o.label, initial: label);
                    final n = double.tryParse(t?.trim() ?? '');
                    if (n != null) s.set(o.key, n.clamp(o.min, o.max));
                  },
                  child: Text(label),
                ),
              ),
            ),
          ]),
        );
      case SType.choice:
        return row(
          wide: true,
          DropdownButtonFormField<String>(
            key: ValueKey(s.s(o.key)),
            initialValue: s.s(o.key),
            isExpanded: true,
            items: [for (final e in choicesOf(o).entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => s.set(o.key, v),
          ),
        );
      case SType.color:
        Future<void> pick() async {
          final c = await pickColor(context, s.i(o.key));
          if (c != null) s.set(o.key, c);
        }
        return row(
          onTap: pick,
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text('#${(s.i(o.key) & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'),
            const SizedBox(width: 10),
            Container(
              width: 34, height: 24,
              decoration: BoxDecoration(
                  color: Color(s.i(o.key)), borderRadius: BorderRadius.circular(Radii.sm), border: Border.all(color: Palette(context).s.outline)),
            ),
          ]),
        );
      case SType.text:
        final dir = o.key == 'dl.dir';
        void store(String v) {
          s.set(o.key, v.trim().isEmpty && o.def == '' ? null : v.trim());
          if (dir) app.library.scan();
        }
        Future<void> edit() async {
          final v = await promptText(context, o.label, initial: s.s(o.key), help: o.hint);
          if (v != null) store(v);
        }
        final value = dir ? app.root : s.s(o.key);
        return row(
          onTap: edit,
          wide: true,
          Row(children: [
            Expanded(
                child: Tooltip(
                    message: value.length > 28 ? value : '',
                    child: Text(value.isEmpty ? tr('Not set') : value,
                        textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: value.isEmpty ? Palette(context).muted : null)))),
            if (dir && !Platform.isAndroid && !Platform.isIOS)
              IconButton(
                  tooltip: tr('Choose folder'),
                  icon: const Icon(Icons.folder_open, size: 18),
                  onPressed: () async {
                    final d = await pickFolder();
                    if (d != null) store(d);
                  }),
            IconButton(tooltip: tr('Edit'), icon: const Icon(Icons.edit_outlined, size: 18), onPressed: edit),
          ]),
        );
    }
  }
}

/// Touch: the whole row is the control.
extension on OptTile {
  Widget _touch(BuildContext context) {
    final s = app.settings, p = Palette(context), text = Theme.of(context).textTheme, k = o.key;
    final changed = !s.isDefault(k);
    final reset = IconButton(icon: const Icon(Icons.undo, size: 20), tooltip: tr('Reset to default'), onPressed: () => s.set(k, null));
    final help = Padding(padding: const EdgeInsets.only(top: 3), child: Text(o.hint, style: text.bodySmall?.copyWith(color: p.muted)));
    Widget row({String? title, String value = '', Widget? trailing, Widget? below, VoidCallback? onTap, bool onTitleLine = false}) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, trailing == null && !changed ? 16 : 8, below == null ? 12 : 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title ?? o.label, style: RowText.title(context)),
                    if (value.isNotEmpty)
                      Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(value, maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: text.bodyMedium?.copyWith(color: p.s.onSurfaceVariant))),
                    if (o.hint.isNotEmpty && !onTitleLine) help,
                  ]),
                ),
                if (changed) reset,
                ?trailing,
              ]),
              // Under the title line across the row, so the value beside the title keeps its room.
              if (o.hint.isNotEmpty && onTitleLine) Padding(padding: EdgeInsets.only(right: changed || trailing != null ? 8 : 0), child: help),
              ?below,
            ]),
          ),
        );
    switch (o.type) {
      case SType.toggle:
        return row(trailing: AppSwitch(label: o.label, value: s.b(k), onChanged: (v) => s.set(k, v)), onTap: () => s.set(k, !s.b(k)));
      case SType.slider when k == 'grid.width' && coversPerRow(context):
        return row(title: tr('Covers per row'), below: const Padding(padding: EdgeInsets.only(top: 8, right: 8, bottom: 8), child: SizedBox(width: double.infinity, child: CoversPerRow())));
      case SType.slider:
        final v = sliderValue(context, o);
        final label = v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);
        return row(
          trailing: TextButton(
            onPressed: () async {
              final t = await promptText(context, o.label, initial: label);
              final n = double.tryParse(t?.trim() ?? '');
              if (n != null) s.set(k, n.clamp(o.min, o.max));
            },
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          below: OptSlider(o),
        );
      case SType.choice:
        final label = choicesOf(o)[s.s(k)] ?? s.s(k);
        final arrow = choiceArrow(context);
        void pick() => showActions(context, [
              MenuAct.header(o.label),
              for (final e in choicesOf(o).entries) MenuAct(e.value, () => s.set(k, e.key), checked: s.s(k) == e.key),
            ]);
        return LayoutBuilder(builder: (context, box) {
          double width(String t, TextStyle? st) => measureText(context, t, st, maxLines: 1).width;
          // Beside the title like a dropdown, taking up to half the row, while the title keeps room
          // for a few words and neither breaks a word; else under it.
          final room = box.maxWidth - 16 - 8 - (changed ? 48 : 0) - 12 - 24;
          final valueRoom = math.min(width(label, text.bodyMedium), room / 2);
          final title = RowText.title(context);
          if (room - valueRoom < math.max(math.min(width(o.label, title), 120), widestWord(context, o.label, title)) ||
              valueRoom < widestWord(context, label, text.bodyMedium)) {
            return row(value: label, trailing: Padding(padding: const EdgeInsets.only(left: 8, right: 8), child: arrow), onTap: pick);
          }
          return row(
            onTitleLine: true,
            trailing: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: room / 2 + 36),
              child: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(label, textAlign: TextAlign.right, maxLines: 3, overflow: TextOverflow.ellipsis, style: text.bodyMedium)),
                  arrow,
                ]),
              ),
            ),
            onTap: pick,
          );
        });
      case SType.color:
        return row(
          value: '#${(s.i(k) & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
          trailing: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Container(
              width: 40, height: 28,
              decoration: BoxDecoration(color: Color(s.i(k)), borderRadius: BorderRadius.circular(Radii.sm), border: Border.all(color: p.s.outline)),
            ),
          ),
          onTap: () async {
            final c = await pickColor(context, s.i(k));
            if (c != null) s.set(k, c);
          },
        );
      case SType.text:
        final dir = k == 'dl.dir', v = dir ? app.root : s.s(k);
        return row(
          value: v.isEmpty ? tr('Not set') : v,
          trailing: Padding(padding: const EdgeInsets.only(left: 8, right: 8), child: Icon(Icons.edit_outlined, size: 20, color: p.muted)),
          onTap: () async {
            final n = await promptText(context, o.label, initial: s.s(k), help: o.hint);
            if (n == null) return;
            s.set(k, n.trim().isEmpty && o.def == '' ? null : n.trim());
            if (dir) app.library.scan();
          },
        );
    }
  }
}

/// The titled card a setting goes in, on a long page.
String _card(String k) => switch (k) {
      _ when k.startsWith('side.') => trKey('Sidebar'),
      _ when k.startsWith('nav.') || k == 'ui.hideBars' => trKey('Navigation'),
      _ when k.startsWith('theme.') || k.startsWith('ui.') => trKey('Look'),
      _ when k.startsWith('grid.badge') || k == 'grid.hideSaved' || k == 'grid.hover' || k == 'grid.longPress' => trKey('Badges and actions'),
      _ when k.startsWith('grid.title') => trKey('Titles'),
      _ when k.startsWith('grid.') => trKey('Layout'),
      _ when k.startsWith('reader.tap') || k == 'reader.wholePage' || k == 'reader.keepZoom' || k == 'reader.wheel' || k == 'reader.hoverMenu' || k == 'reader.doubleTapZoom' || k == 'reader.fastTaps' || k == 'reader.volumeKeys' => trKey('Mouse and touch'),
      'reader.mode' || 'reader.modeStrip' || 'reader.stripKinds' || 'reader.double' || 'reader.coverAlone' || 'reader.fit' => trKey('Pages'),
      _ when k.startsWith('reader.') => trKey('Behavior'),
      'dl.dir' || 'dl.format' || 'dl.folder' || 'dl.chapter' || 'dl.file' => trKey('Files'),
      'dl.autoResume' || 'dl.syncFavs' || 'dl.syncDeleted' => trKey('On start'),
      _ when k.startsWith('dl.') => trKey('Transfers'),
      _ when k.startsWith('net.') => trKey('Connection'),
      _ => '',
    };

/// The settings of one page: the ones most people set and the ones already changed, then the
/// rest under "More options".
class OptList extends StatefulWidget {
  final String group;
  final String? title;

  /// Shown elsewhere on the page.
  final Set<String> except;
  const OptList(this.group, {super.key, this.title, this.except = const {}});
  @override
  State<OptList> createState() => _OptListState();
}

class _OptListState extends State<OptList> {
  // Decided as the page opens: a row stays where it is while it's being changed.
  late final _first = {
    for (final o in options.where((o) => o.group == widget.group))
      if (o.main || !app.settings.isDefault(o.key)) o.key,
  };
  var _more = false;

  @override
  Widget build(BuildContext context) {
    final other = isDesktop(context) ? 'touch' : 'desktop';
    final all = [for (final o in options) if (o.group == widget.group && o.ui != other && _applies(o)) o];
    Widget section(String? title, Iterable<Opt> shown) {
      Widget rows() => Section(title: title, children: [
            for (final o in shown) ...[
              OptTile(o, key: ValueKey(o.key)),
              if (o.key == 'dl.dir') for (final f in app.linked.folders) LinkedFolderRow(f, key: ValueKey(f)),
            ],
          ]);
      return shown.any((o) => o.key == 'dl.dir') ? ListenableBuilder(listenable: app.linked, builder: (_, _) => rows()) : rows();
    }
    if (!all.any((o) => o.main)) return section(widget.title, all);
    final rest = <String, List<Opt>>{};
    all.removeWhere((o) => widget.except.contains(o.key));
    final first = all.where((o) => _first.contains(o.key));
    for (final o in all.where((o) => !_first.contains(o.key))) {
      rest.putIfAbsent(_card(o.key), () => []).add(o);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (first.isNotEmpty) section(widget.title, first),
      if (rest.isNotEmpty)
        Section(children: [
          Semantics(
            expanded: _more,
            child: FieldRow(
              title: tr('More options'),
              small: true,
              control: Icon(_more ? Icons.expand_less : Icons.expand_more, color: Palette(context).muted),
              onTap: () => setState(() => _more = !_more),
            ),
          ),
        ]),
      if (_more)
        for (final e in rest.entries) section(e.key.isEmpty ? null : tr(e.key), e.value),
    ]);
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String filter = '';
  final _list = ScrollController();
  var _was = nav.current;
  var _visit = 0; // new keys: search, page and the list's stored place start over

  @override
  void initState() {
    super.initState();
    nav.topSignal.addListener(_toTop);
    nav.addListener(_left);
  }

  @override
  void dispose() {
    nav.topSignal.removeListener(_toTop);
    nav.removeListener(_left);
    _list.dispose();
    super.dispose();
  }

  // Coming back from another section opens the list at its top, like the first time.
  void _left() {
    final was = _was;
    _was = nav.current;
    if (was != 'settings' || nav.current == 'settings') return;
    nav.keys['settings']!.currentState?.popUntil((r) => r.isFirst);
    nav.settingsCategory.value = null;
    setState(() {
      filter = '';
      _visit++;
    });
  }

  // Tapping Settings again goes back to the list, then to its top.
  void _toTop() {
    if (nav.current != 'settings') return;
    if (_list.hasClients) {
      Motion.scroll(_list, 0);
    } else {
      setState(() => filter = '');
      nav.settingsCategory.value = null;
    }
  }

  bool _shows(_Cat c) => c.ui != (isDesktop(context) ? 'touch' : 'desktop');
  Iterable<_Cat> get _all => _cats.values.expand((c) => c).where(_shows);

  Widget _heading(_Cat c) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Text(tr(c.name), style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)));

  Widget _page(_Cat c, {bool heading = false}) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (heading) _heading(c),
        if (c.page != null)
          c.page!()
        else ...[
          OptList(c.name, key: ValueKey(c.name)),
          if (c.name == 'Search' && app.settings.versionsApart.isNotEmpty)
            Section(children: [
              FieldRow(
                title: tr('Copies kept apart'),
                help: plural(app.settings.versionsApart.length, '1 pair', '{n} pairs'),
                control: TextButton(onPressed: () => app.settings.versionsApart = {}, child: Text(tr('Join again'))),
              ),
            ]),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
                icon: const Icon(Icons.undo, size: 18), label: Text(tr('Reset {page}', {'page': tr(c.name).toLowerCase()})), onPressed: () => app.settings.resetGroup(c.name)),
          ),
        ],
      ]);

  Widget _results() {
    final words = fold(filter.trim()).split(RegExp(r'\s+'));
    final hits = [
      for (final o in options)
        if (_applies(o) && words.every(fold('${o.group} ${o.title} ${o.help} ${o.choices.values.join(' ')} ${tr(o.group)} ${o.label} ${o.hint} ${o.choiceLabels.values.join(' ')}').contains)) o
    ];
    final pages = [
      for (final c in _all)
        if (c.page != null && words.every(fold('${c.name} ${c.help} ${tr(c.name)} ${tr(c.help)}').contains)) c
    ];
    if (hits.isEmpty && pages.isEmpty) return EmptyState(Icons.search_off, tr('No settings found'));
    final groups = <String, List<Opt>>{};
    for (final o in hits) {
      groups.putIfAbsent(o.group, () => []).add(o);
    }
    return Column(children: [
      if (pages.isNotEmpty)
        Section(title: tr('Pages'), children: [
          for (final c in pages)
            ListTile(leading: Icon(c.icon), title: Text(tr(c.name)), onTap: () => _open(c)),
        ]),
      for (final e in groups.entries)
        Section(title: tr(e.key), children: [for (final o in e.value) OptTile(o, key: ValueKey(o.key))]),
    ]);
  }

  void _open(_Cat c) {
    setState(() => filter = '');
    nav.settingsCategory.value = c.name;
  }

  @override
  Widget build(BuildContext context) => SettingsLook(child: KeyedSubtree(key: ValueKey(_visit), child: _build(context)));

  Widget _build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, nav.settingsCategory]),
        builder: (context, _) => WidthBuilder(builder: (context, width) {
          final p = Palette(context), desk = isDesktop(context), tiled = settingsLook(context);
          final two = desk ? width > 720 : touchColumns(context, width, min: 800);
          final current = _all.where((c) => c.name == nav.settingsCategory.value).firstOrNull;
          final pad = settingsPadding(context);
          // The list keeps its place while a page is open. Only it has a storage key: pages start at the top.
          Widget scroll(Widget w, {bool list = false}) => SingleChildScrollView(
                key: list ? PageStorageKey('settings-list $_visit') : ValueKey('${nav.settingsCategory.value}${filter.isEmpty}'),
                controller: list ? _list : null,
                padding: withBarRoom(context, pad),
                child: Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: w)),
              );
          Widget page(_Cat c, {required bool heading}) => switch (c.list) {
                final list? => KeyedSubtree(key: ValueKey(c.name), child: list(heading: heading ? _heading(c) : null)),
                null => scroll(_page(c, heading: heading)),
              };
          final search = SearchBox(tr('Search settings'), width: 600, onChanged: (v) => setState(() => filter = v));

          if (!two) {
            if (current != null && filter.isEmpty) {
              return PopScope(
                canPop: false,
                onPopInvokedWithResult: (didPop, _) => didPop ? null : nav.settingsCategory.value = null,
                child: Pane(
                  title: tr(current.name),
                  onBack: () => nav.settingsCategory.value = null,
                  actions: [if (desk) BarAction(Icons.list, tr('All settings'), () => nav.settingsCategory.value = null)],
                  body: page(current, heading: desk),
                ),
              );
            }
            return Pane(
              title: tr('Settings'),
              toolbar: search,
              body: filter.isNotEmpty
                  ? scroll(_results())
                  : scroll(list: true, Column(children: [
                      for (final g in _cats.entries)
                        Section(title: tr(g.key), children: [
                          for (final c in g.value.where(_shows))
                            if (tiled) _catTile(context, c) else ListTile(
                                leading: Icon(c.icon, color: desk ? null : p.s.primary),
                                title: Text(tr(c.name), style: desk ? null : RowText.title(context)?.copyWith(fontWeight: FontWeight.w600)),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => _open(c)),
                        ]),
                    ])),
            );
          }

          final shown = current ?? _all.firstWhere((c) => c.name == 'Appearance');
          Widget item(_Cat c, {required bool first, required bool last}) {
            final on = filter.isEmpty && c == shown;
            if (desk) return SideItem(icon: c.icon, label: tr(c.name), tooltip: tr(c.help), selected: on, onTap: () => _open(c));
            if (tiled) return SettingsTile(first: first, last: last, selected: on, child: _catTile(context, c, selected: on));
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: ListTile(
                selected: on,
                selectedTileColor: p.s.primaryContainer,
                selectedColor: p.s.onPrimaryContainer,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
                leading: Icon(c.icon, color: on ? null : p.s.primary),
                title: Text(tr(c.name), style: RowText.title(context)?.copyWith(fontWeight: FontWeight.w600)),
                onTap: () => _open(c),
              ),
            );
          }

          return Pane(
            title: tr('Settings'),
            body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                width: desk ? 236 : 320,
                decoration: BoxDecoration(border: Border(right: BorderSide(color: p.border))),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(children: [
                    Padding(padding: const EdgeInsets.fromLTRB(12, 14, 12, 4), child: search),
                    Expanded(
                      child: ListView(controller: _list, padding: withBarRoom(context, const EdgeInsets.fromLTRB(8, 4, 8, 16)), children: [
                        for (final g in _cats.entries) ...[
                          Padding(
                            padding: EdgeInsets.fromLTRB(desk ? 10 : tiled ? 16 : 14, desk ? 14 : 18, 10, desk ? 4 : tiled ? 10 : 6),
                            child: desk
                                ? Text(tr(g.key).toUpperCase(),
                                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: p.muted, fontWeight: FontWeight.w700, letterSpacing: .8))
                                : Text(tr(g.key),
                                    style: Theme.of(context).textTheme.titleSmall?.copyWith(color: tiled ? p.s.primary : p.muted, fontWeight: tiled ? FontWeight.w600 : FontWeight.w700)),
                          ),
                          for (final (i, c) in g.value.where(_shows).indexed) item(c, first: i == 0, last: i == g.value.where(_shows).length - 1),
                        ],
                      ]),
                    ),
                  ]),
                ),
              ),
              Expanded(child: filter.isNotEmpty ? scroll(_results()) : page(shown, heading: true)),
            ]),
          );
        }),
      );
}

extension on _SettingsScreenState {
  Widget _catTile(BuildContext context, _Cat c, {bool selected = false}) => ListTile(
        minTileHeight: 64,
        selected: selected,
        selectedColor: Palette(context).s.onPrimaryContainer,
        leading: settingsIcon(context, c.icon),
        title: Text(tr(c.name), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w500)),
        onTap: () => _open(c),
      );
}

class BackupPage extends StatefulWidget {
  const BackupPage({super.key});
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  List<EarlierLibrary> _libraries = const [];
  List<UndoneImport> _undone = const [];
  List<BeforeRestore> _restored = const [];

  @override
  void initState() {
    super.initState();
    app.mihonImport.addListener(_look);
    unawaited(_look());
  }

  @override
  void dispose() {
    app.mihonImport.removeListener(_look);
    super.dispose();
  }

  Future<void> _look() async {
    try {
      final l = await app.shelf.earlier(), u = await app.mihonImport.undone(), b = await app.backups.earlier();
      if (!mounted) return;
      setState(() {
        _libraries = l;
        _undone = u;
        _restored = b;
      });
    } on StateError {
      // hon.db can't be read: the save banner says so.
    }
  }

  /// [change], with why it couldn't be made.
  Future<void> _change(Future<void> Function() change) async {
    String? why;
    try {
      await change();
    } on Exception catch (e) {
      why = '$e';
    } on StateError catch (e) {
      why = e.message;
    }
    if (why != null && mounted) toast(context, why);
    await _look();
  }

  String _when(BuildContext context, DateTime at) => '${dayLabel(context, DateUtils.dateOnly(at))}, ${TimeOfDay.fromDateTime(at).format(context)}';

  Widget _earlier(BuildContext context, IconData icon, String title, String when, Future<void> Function() back, {String? ask, String? what, String? ok}) => FieldRow(
        leading: Icon(icon),
        title: title,
        help: when,
        control: Icon(Icons.chevron_right, color: Palette(context).muted),
        small: true,
        onTap: () async {
          if (await confirm(context, ask ?? tr('Go back to this version?'), what ?? tr("What's there now is kept here too."), ok: ok ?? tr('Go back'))) await _change(back);
        },
      );

  Future<void> _export(BuildContext context) async {
    try {
      final p = await saveText('hon_settings.json', const JsonEncoder.withIndent('  ').convert(app.settings.export()));
      if (p != null && context.mounted) toast(context, tr('Saved to {path}', {'path': p}));
    } catch (e) {
      if (context.mounted) toast(context, '$e');
    }
  }

  Future<void> _import(BuildContext context) async {
    try {
      final f = await pickFile();
      if (f == null) return;
      final j = jsonDecode(utf8.decode(f));
      if (!Settings.isExport(j)) throw FormatException(tr('Not a settings file'));
      if (!context.mounted ||
          !await confirm(context, tr('Replace all settings?'), tr('You can go back to the ones you have now.'), ok: tr('Replace'), danger: true)) {
        return;
      }
      await _change(() => app.earlierSettings.import((j as Map).cast<String, dynamic>()));
    } catch (e) {
      if (context.mounted) toast(context, tr('Import failed: {error}', {'error': e}));
    }
  }

  Future<void> _exportLibrary(BuildContext context) async {
    try {
      final p = await saveText('hon_library.json', const JsonEncoder.withIndent('  ').convert(await app.shelf.exportJson()));
      if (p != null && context.mounted) toast(context, tr('Saved to {path}', {'path': p}));
    } catch (e) {
      if (context.mounted) toast(context, '$e');
    }
  }

  Future<void> _importLibrary(BuildContext context) async {
    try {
      final f = await pickFile();
      if (f == null) return;
      final j = jsonDecode(utf8.decode(f));
      final n = Shelf.titlesIn(j);
      if (!context.mounted ||
          !await confirm(context, tr('Replace your library list?'), tr('Titles now: {now}. In the file: {n}. Nothing on disk is deleted, and you can go back.', {'now': app.shelf.entries.length, 'n': n}),
              ok: tr('Replace'), danger: true)) {
        return;
      }
      await _change(() => app.shelf.import(j));
    } catch (e) {
      if (context.mounted) toast(context, tr('Import failed: {error}', {'error': e}));
    }
  }

  /// What can be saved to a file and read from one. [names]: what a screen reader calls the buttons.
  Widget _kept(BuildContext context, IconData icon, String title, String holds, {required (String, String) names, required VoidCallback export, required VoidCallback import}) {
    Widget button(IconData icon, String text, String name, VoidCallback press) => Expanded(
        child: OutlinedButton(
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: Gaps.wide)),
            onPressed: press,
            child: Semantics(
                label: name,
                excludeSemantics: true,
                child: LayoutBuilder(
                    builder: (context, box) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          // The label needs the room more than its icon.
                          if (18 + Gaps.min + measureText(context, text, null).width <= box.maxWidth) ...[Icon(icon, size: 18), const SizedBox(width: Gaps.min)],
                          Flexible(child: SlotLabel(text, maxLines: 1)),
                        ])))));
    return FieldRow(
      leading: Icon(icon),
      title: title,
      help: holds,
      wide: true,
      control: Row(children: [
        button(Icons.save_alt, tr('Export…'), names.$1, export),
        const SizedBox(width: Gaps.min),
        button(Icons.file_open_outlined, tr('Import…'), names.$2, import),
      ]),
    );
  }

  Widget _action(IconData icon, String title, VoidCallback act, {Widget control = const SizedBox()}) =>
      FieldRow(leading: Icon(icon), title: title, control: control, small: true, onTap: act);

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([app.earlierSettings, app.settings, app.shelf]), builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final titles = app.shelf.entries.length, categories = app.shelf.categories.length, rules = app.settings.rules.length;
    final changed = options.where((o) => !app.settings.isDefault(o.key)).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Section(title: tr('Backup'), children: [
        _kept(context, Icons.inventory_2_outlined, tr('Full backup'), tr('Library, history, settings, filters and extensions'),
            names: (tr('Export a full backup'), tr('Import a full backup')), export: () => exportBackup(context), import: () async {
              await importBackup(context);
              await _look();
            }),
        _kept(context, Icons.collections_bookmark_outlined, tr('Library'),
            [plural(titles, '1 title', '{n} titles'), if (categories > 0) plural(categories, '1 category', '{n} categories')].join(' · '),
            names: (tr('Export library'), tr('Import library')), export: () => _exportLibrary(context), import: () => _importLibrary(context)),
        _kept(context, Icons.tune, tr('Settings and filters'),
            [plural(changed, '1 setting changed', '{n} settings changed'), if (rules > 0) plural(rules, '1 filter', '{n} filters')].join(' · '),
            names: (tr('Export settings and filters'), tr('Import settings and filters')), export: () => _export(context), import: () => _import(context)),
      ]),
      const AutoBackupRows(),
      Section(title: tr('From another app'), children: [
        _action(Icons.move_to_inbox_outlined, tr('Import from Mihon'), () => openMihonImport(context), control: Icon(Icons.chevron_right, color: Palette(context).muted)),
      ]),
      if (_restored.isNotEmpty || _undone.isNotEmpty || _libraries.isNotEmpty || app.earlierSettings.times.isNotEmpty)
        Section(title: tr('Earlier versions'), children: [
          for (final b in _restored)
            _earlier(context, Icons.inventory_2_outlined, tr('Before importing a backup'), '${_when(context, b.at)} · ${plural(b.titles, '1 title', '{n} titles')}', () => app.undoRestore(b)),
          for (final u in _undone)
            _earlier(context, Icons.move_to_inbox_outlined, tr('Mihon import'), [_when(context, u.at), if (u.titles > 0) plural(u.titles, '1 title', '{n} titles')].join(' · '),
                () => app.mihonImport.bringBack(u),
                ask: tr('Bring the import back?'), what: tr('Its titles, categories and read chapters return. Nothing you have now goes.'), ok: tr('Bring back')),
          for (final l in _libraries)
            _earlier(context, Icons.collections_bookmark_outlined, tr('Library'), '${_when(context, l.at)} · ${plural(l.titles, '1 title', '{n} titles')}', () => app.shelf.goBack(l)),
          for (final at in app.earlierSettings.times) _earlier(context, Icons.tune, tr('Settings and filters'), _when(context, at), () => app.earlierSettings.goBack(at)),
        ]),
      Section(title: tr('Reset'), children: [
        _action(Icons.cleaning_services_outlined, tr('Clear image cache'), () async {
          await app.images.clear();
          if (context.mounted) toast(context, tr('Cache cleared'));
        }),
        _action(Icons.restart_alt, tr('Reset everything…'), () async {
          if (await confirm(context, tr('Reset everything?'), tr('Settings, filters, tabs and saved searches go back to their defaults. You can bring them back here.'), ok: tr('Reset'), danger: true)) {
            await _change(app.earlierSettings.resetAll);
          }
        }),
      ]),
    ]);
  }
}

class TabsPage extends StatelessWidget {
  const TabsPage({super.key});
  @override
  Widget build(BuildContext context) {
    final tabs = app.settings.tabs;
    Future<void> edit(int i) async {
      final r = await editQuery(context, tabs[i], withName: true);
      if (r != null) app.settings.editTabs(tabs, [...tabs]..[i] = r);
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Section(children: [
        for (final o in options.where((o) => o.group == 'Feeds')) OptTile(o, key: ValueKey(o.key)),
      ]),
      Section(
        title: tr('Your feeds'),
        trailing: TextButton(
            onPressed: () async {
              if (await confirm(context, tr('Reset your feeds?'), tr('Your feeds go back to the ones Hon starts with.'), ok: tr('Reset'), danger: true)) {
                app.settings.set('tabs', null);
              }
            },
            child: Text(tr('Reset…'))),
        children: [
          TiledRows(child: ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            proxyDecorator: settingsLook(context) ? settingsDragProxy : null,
            onReorderItem: (a, b) {
              final l = [...tabs];
              l.insert(b, l.removeAt(a));
              app.settings.editTabs(tabs, l);
            },
            children: [
              for (final (i, t) in tabs.indexed)
                _DragRow(
                  key: ValueKey('$i ${t.name}'),
                  index: i,
                  last: i == tabs.length - 1,
                  title: t.name,
                  help: describe(t),
                  onTap: () => edit(i),
                  actions: [
                    IconButton(tooltip: tr('Edit'), icon: const Icon(Icons.edit_outlined, size: 18), onPressed: () => edit(i)),
                    IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.delete_outline, size: 18), onPressed: () => removeFeed(context, tabs, i)),
                  ],
                ),
            ],
          )),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          icon: const Icon(Icons.add, size: 18),
          label: Text(tr('Add a feed')),
          onPressed: app.sources.isEmpty ? null : () async {
            final t = await editQuery(context, FeedTab(tr('New feed'), searchSource, SearchQuery()), withName: true);
            if (t != null) app.settings.tabs = [...app.settings.tabs, t];
          },
        ),
      ),
    ]);
  }
}

class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, app.shelf.categorySettings, app.settings]),
        builder: (context, _) {
          final cats = app.shelf.categories;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CategoryEditor(),
            const SizedBox(height: 16),
            Section(
              title: tr('Site favorites'),
              trailing: TextButton(onPressed: favoriteSources().isEmpty ? null : () => importFavoritesDialog(context), child: Text(tr('Import…'))),
              children: [
                for (final c in [app.shelf.all, ...cats])
                  for (final i in c.imports)
                    FieldRow(
                      title: '${app.sources[i.source]?.name ?? i.source}${i.folder.isEmpty ? '' : ' ${tr('(folder {name})', {'name': i.folder})}'} → ${c.id == Shelf.allId ? tr('All') : c.name}',
                      control: IconButton(
                          tooltip: tr('Stop pulling'),
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            c.imports.remove(i);
                            app.shelf.categoryChanged(c);
                          }),
                    ),
                for (final s in app.sources.values.where((s) => s.hasFavorites && s.canEditFavorites))
                  FieldRow(
                    title: tr('Adding to the library also favorites on {site}', {'site': s.name}),
                    help: s.signedIn ? '' : tr('Needs you signed in to {site}', {'site': s.name}),
                    control: AppSwitch(
                        value: app.settings.mirrorFavorites.contains(s.id),
                        onChanged: (v) => app.settings.mirrorFavorites =
                            v ? {...app.settings.mirrorFavorites, s.id} : ({...app.settings.mirrorFavorites}..remove(s.id))),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            OptList('Library', title: tr('Adding and showing')),
          ]);
        },
      );
}

/// Reorder, rename, delete, and choose which are checked for new chapters. In Settings › Library
/// and on the Categories page.
class CategoryEditor extends StatelessWidget {
  const CategoryEditor({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, app.shelf.categorySettings]),
        builder: (context, _) {
          final cats = app.shelf.categories;
          String help(ShelfCategory c) {
            final n = c.id == Shelf.allId ? app.shelf.entries.length : app.shelf.entries.values.where((e) => e.categories.contains(c.id)).length;
            return [
              plural(n, '1 title', '{n} titles'),
              if (c.check) tr('checked for new chapters'),
              if (c.autoDownload) tr('downloads them'),
            ].join(' · ');
          }

          Widget options(ShelfCategory c) => MenuButton(moreIcon(context), tr('Options for “{name}”', {'name': c.name}), () => [
                MenuAct(tr('Check for new chapters'), () {
                  c.check = !c.check;
                  app.shelf.categoryChanged(c);
                }, icon: Icons.new_releases_outlined, checked: c.check),
                MenuAct(tr('Download new chapters'), () {
                  c.autoDownload = !c.autoDownload;
                  app.shelf.categoryChanged(c);
                }, icon: Icons.download_outlined, checked: c.autoDownload),
                if (c.id != Shelf.allId) ...[
                  const MenuAct.divider(),
                  MenuAct(tr('Rename…'), () => renameCategory(context, c), icon: Icons.edit_outlined),
                  MenuAct(tr('Delete…'), () => deleteCategory(context, c), icon: Icons.delete_outline, danger: true),
                ],
              ]);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Section(
              title: tr('Categories'),
              trailing: TextButton.icon(icon: const Icon(Icons.add, size: 18), label: Text(tr('New')), onPressed: () => newCategory(context)),
              children: [
                // Lined up with the rows below, past their drag handles; it's always first so it has none.
                FieldRow(title: tr('All'), help: help(app.shelf.all), small: true, leading: const SizedBox(width: 16), control: options(app.shelf.all)),
                if (cats.isNotEmpty)
                  TiledRows(child: ReorderableListView(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    proxyDecorator: settingsLook(context) ? settingsDragProxy : null,
                    onReorderItem: (a, b) => app.shelf.moveCategory(a, b),
                    children: [
                      for (final (i, c) in cats.indexed)
                        _DragRow(
                          key: ValueKey(c.id),
                          index: i,
                          first: false,
                          last: i == cats.length - 1,
                          title: c.name,
                          help: help(c),
                          onTap: () => renameCategory(context, c),
                          actions: [options(c)],
                        ),
                    ],
                  )),
              ],
            ),
          ]);
        },
      );
}

/// From the library's menu and tabs.
class CategoriesScreen extends StatelessWidget {
  const CategoriesScreen({super.key});

  @override
  Widget build(BuildContext context) => SettingsLook(child: Builder(builder: _body));

  Widget _body(BuildContext context) => Pane(
        title: tr('Categories'),
        onBack: () => Navigator.of(context).maybePop(),
        body: ListView(
          padding: withBarRoom(context, EdgeInsets.all(isDesktop(context) ? 24 : 16)),
          children: const [CategoryEditor()],
        ),
      );
}

class _DragRow extends StatelessWidget {
  final int index;
  final String title, help;
  final IconData? icon;
  final VoidCallback? onTap;
  final List<Widget> actions;
  /// Its place in its settings group, for the tile's corners; first defaults to index 0.
  final bool? first;
  final bool last;
  const _DragRow(
      {super.key, required this.index, this.first, required this.last, required this.title, this.help = '', this.icon, this.onTap, this.actions = const []});
  @override
  Widget build(BuildContext context) {
    final p = Palette(context), tiled = settingsLook(context);
    final Widget row = Builder(
      builder: (context) => InkWell(
        customBorder: tiled ? ListTileTheme.of(context).shape : null,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(8, tiled ? 8 : 4, 8, tiled ? 8 : 4),
          child: Row(children: [
            ReorderableDragStartListener(
              index: index,
              child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Padding(padding: const EdgeInsets.all(8), child: Icon(Icons.drag_indicator, size: 20, color: p.muted))),
            ),
            Expanded(
              child: KeepWords(
                need: widestWord(context, title, const TextStyle(fontWeight: FontWeight.w500)),
                lead: icon == null
                    ? null
                    : Padding(padding: EdgeInsets.only(right: tiled ? 16 : 12), child: tiled ? settingsIcon(context, icon!) : Icon(icon, size: 19)),
                main: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
                  if (help.isNotEmpty)
                    Text(help, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted)),
                ]),
                side: actions.isEmpty ? null : Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            ),
          ]),
        ),
      ),
    );
    if (tiled) return SettingsTile(first: first ?? index == 0, last: last, child: row);
    return Material(color: p.card, child: row);
  }
}

class NavPage extends StatelessWidget {
  const NavPage({super.key});
  @override
  Widget build(BuildContext context) {
    final order = app.settings.nav;
    final off = allSections.where((n) => !order.contains(n)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Section(
        title: tr('Shown'),
        trailing: TextButton(onPressed: () => app.settings.set('nav', null), child: Text(tr('Reset'))),
        children: [
          TiledRows(child: ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            proxyDecorator: settingsLook(context) ? settingsDragProxy : null,
            onReorderItem: (a, b) {
              final l = [...order];
              l.insert(b, l.removeAt(a));
              app.settings.nav = l;
            },
            children: [
              for (final (i, n) in order.indexed)
                _DragRow(key: ValueKey(n), index: i, last: i == order.length - 1, icon: sections[n]!.$2, title: sections[n]!.$1, actions: [
                  AppSwitch(label: tr('Show {section}', {'section': sections[n]!.$1}), value: true, onChanged: n == 'settings' || order.length <= 2 ? null : (_) => app.settings.nav = [...order]..remove(n)),
                ]),
            ],
          )),
        ],
      ),
      if (off.isNotEmpty)
        Section(title: tr('Hidden'), children: [
          for (final n in off)
            FieldRow(title: sections[n]!.$1, small: true, control: AppSwitch(value: false, onChanged: (_) => app.settings.nav = [...order, n])),
        ]),
    ]);
  }
}

Map<String, String> get readerActions => {
  'next': tr('Next page'), 'prev': tr('Previous page'), 'first': tr('First page'), 'last': tr('Last page'),
  'menu': tr('Show or hide the bars'), 'auto': tr('Auto-advance'), 'mode': tr('Change reading mode'),
  'fullscreen': tr('Full screen'), 'close': tr('Close reader'),
  'zoomIn': tr('Zoom in'), 'zoomOut': tr('Zoom out'), 'zoomReset': tr('Reset zoom'),
};

Map<String, String> get appActions => {
  'app.search': tr('Search'), 'app.back': tr('Go back'), 'app.refresh': tr('Refresh'), 'app.sidebar': tr('Collapse or expand sidebar'),
  'app.fullscreen': tr('Full screen'), 'app.settings': tr('Open settings'), 'app.blacklist': tr('Open filters'),
  'app.selectAll': tr('Select all titles'), 'app.zoomIn': tr('Bigger covers'), 'app.zoomOut': tr('Smaller covers'),
};

class KeysPage extends StatelessWidget {
  const KeysPage({super.key});

  Future<String?> _listen(BuildContext context) => showDialog<String>(
        animationStyle: Motion.popup,
        context: context,
        builder: (c) => Focus(
          autofocus: true,
          onKeyEvent: (_, e) {
            if (e is KeyDownEvent && !isModifier(e.logicalKey) && keyName(e.logicalKey).isNotEmpty) Navigator.pop(c, chordOf(e));
            return KeyEventResult.handled;
          },
          child: AlertDialog(title: Text(tr('Press a key or combination…')), content: Text(tr('Click outside to cancel'))),
        ),
      );

  Widget _group(BuildContext context, String title, Map<String, String> actions) => Section(
        title: title,
        children: [
          for (final a in actions.entries)
            FieldRow(
              title: a.value,
              wide: true,
              control: Wrap(alignment: WrapAlignment.end, spacing: Gaps.min, runSpacing: Gaps.min, children: [
                for (final k in app.settings.keysFor(a.key))
                  InputChip(
                      label: Text(k),
                      onDeleted: () => app.settings.setKeys(a.key, [...app.settings.keysFor(a.key)]..remove(k))),
                ActionChip(
                  label: Text(tr('+ Add')),
                  onPressed: () async {
                    final k = await _listen(context);
                    if (k == null) return;
                    // One key per action within each group.
                    for (final o in actions.keys) {
                      final l = app.settings.keysFor(o);
                      if (o != a.key && l.contains(k)) app.settings.setKeys(o, [...l]..remove(k));
                    }
                    app.settings.setKeys(a.key, {...app.settings.keysFor(a.key), k}.toList());
                  },
                ),
              ]),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _group(context, tr('Everywhere'), appActions),
        _group(context, tr('Reader'), readerActions),
        Section(title: tr('Mouse'), children: [
          FieldRow(title: tr('Right-click'), wide: true, control: Text(tr('Menu for titles, tags, rules and sidebar'))),
          FieldRow(title: tr('Ctrl + click, Shift + click'), wide: true, control: Text(tr('Select several titles'))),
          FieldRow(title: tr('Ctrl + wheel'), wide: true, control: Text(tr('Cover size, or zoom in the reader'))),
          FieldRow(title: tr('Back button'), wide: true, control: Text(tr('Go back'))),
        ]),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
              icon: const Icon(Icons.undo, size: 18), label: Text(tr('Reset shortcuts')), onPressed: () => app.settings.set('keys', null)),
        ),
      ]);
}

/// A setting's slider. App size changes when the finger lifts: resizing everything under a
/// moving finger would move the slider away from it.
class OptSlider extends StatefulWidget {
  final Opt o;
  const OptSlider(this.o, {super.key});

  @override
  State<OptSlider> createState() => _OptSliderState();
}

class _OptSliderState extends State<OptSlider> {
  double? _held;
  bool get _onRelease => widget.o.key == 'theme.uiScale';

  @override
  Widget build(BuildContext context) {
    final o = widget.o, s = app.settings;
    return AppSlider(
      value: _held ?? sliderValue(context, o),
      min: o.min,
      max: o.max,
      divisions: o.divisions == 0 ? null : o.divisions,
      label: _held == null ? null : '${(_held! * 100).round()}%',
      onChanged: (x) => _onRelease ? setState(() => _held = x) : s.set(o.key, x),
      onChangeEnd: _onRelease
          ? (x) {
              setState(() => _held = null);
              s.set(o.key, x);
            }
          : null,
    );
  }
}

