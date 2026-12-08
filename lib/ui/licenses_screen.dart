import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/license_text.dart';
import '../core/l10n.dart';
import 'desktop.dart';
import 'shell.dart';
import 'tokens.dart';

/// With the distinct license texts it ships under.
class LicensePackage {
  final String name;
  final List<String> texts;
  const LicensePackage(this.name, this.texts);
  String get count => plural(texts.length, '1 license', '{n} licenses');
}

const appName = 'Hon';

/// Hon's own first, then every bundled package by name.
Future<List<LicensePackage>> loadLicenses() async {
  final by = <String, Set<String>>{};
  await for (final e in LicenseRegistry.licenses) {
    final t = e is LicenseEntryWithLineBreaks
        ? e.text
        : e.paragraphs.map((p) => '${'    ' * p.indent.clamp(0, 3)}${p.text}').join('\n\n');
    for (final pk in e.packages) {
      (by[pk] ??= <String>{}).add(t.trim());
    }
  }
  final own = await rootBundle.loadString('LICENSE', cache: false).catchError((_) => '');
  return [
    if (own.isNotEmpty) LicensePackage(appName, [own]),
    for (final k in by.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())))
      LicensePackage(k, by[k]!.toList()),
  ];
}

class LicensesPage extends StatefulWidget {
  final String? version;
  const LicensesPage({super.key, this.version});
  @override
  State<LicensesPage> createState() => _LicensesPageState();
}

class _LicensesPageState extends State<LicensesPage> {
  late final Future<List<LicensePackage>> _load = loadLicenses();
  String filter = '';
  String? open; // shown package; on narrow screens null is the list

  @override
  Widget build(BuildContext context) => FutureBuilder<List<LicensePackage>>(
        future: _load,
        builder: (context, snap) => WidthBuilder(builder: (context, width) {
          final all = snap.data;
          final desk = isDesktop(context), two = desk && width > 720;
          final subtitle = all == null ? null : plural(all.length, '1 package', '{n} packages');
          if (all == null) {
            return Pane(
              title: tr('Licenses'),
              onBack: () => Navigator.of(context).maybePop(),
              body: Center(
                  child: snap.hasError ? Text(tr('The licenses could not be read: {error}', {'error': snap.error})) : const CircularProgressIndicator()),
            );
          }
          final q = filter.trim().toLowerCase();
          final shown = [for (final pk in all) if (q.isEmpty || pk.name.toLowerCase().contains(q)) pk];
          final search = SearchBox(tr('Search packages'), width: 600, onChanged: (v) => setState(() => filter = v));
          final current = all.where((pk) => pk.name == open).firstOrNull;

          if (!two) {
            if (current != null) {
              return PopScope(
                canPop: false,
                onPopInvokedWithResult: (didPop, _) => didPop ? null : setState(() => open = null),
                child: Pane(
                  title: current.name,
                  onBack: () => setState(() => open = null),
                  body: _LicenseText(current, version: widget.version, padding: EdgeInsets.all(desk ? 28 : 16), heading: false),
                ),
              );
            }
            return Pane(
              title: tr('Licenses'),
              subtitle: subtitle,
              onBack: () => Navigator.of(context).maybePop(),
              toolbar: search,
              body: shown.isEmpty
                  ? const _NoMatch()
                  : ListView.builder(
                      padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)),
                      itemCount: shown.length,
                      itemBuilder: (context, i) => CardPiece(
                        first: i == 0,
                        last: i == shown.length - 1,
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          if (i > 0) Divider(height: 1, thickness: 1, color: Palette(context).border.withValues(alpha: .6)),
                          ListTile(
                            title: Text(shown[i].name, style: shown[i].name == appName ? const TextStyle(fontWeight: FontWeight.w700) : null),
                            subtitle: Text(shown[i].count),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => setState(() => open = shown[i].name),
                          ),
                        ]),
                      ),
                    ),
            );
          }

          final p = Palette(context);
          final selected = current ?? all.first;
          return Pane(
            title: tr('Licenses'),
            subtitle: subtitle,
            body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                width: 260,
                decoration: BoxDecoration(border: Border(right: BorderSide(color: p.border))),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(children: [
                    Padding(padding: const EdgeInsets.fromLTRB(12, 14, 12, 4), child: search),
                    Expanded(
                      child: shown.isEmpty
                          ? const _NoMatch()
                          : ListView.builder(
                              padding: withBarRoom(context, const EdgeInsets.fromLTRB(8, 8, 8, 16)),
                              itemCount: shown.length,
                              itemBuilder: (_, i) => SideItem(
                                label: shown[i].name,
                                badge: shown[i].texts.length > 1 ? '${shown[i].texts.length}' : '',
                                tooltip: shown[i].count,
                                selected: shown[i] == selected,
                                onTap: () => setState(() => open = shown[i].name),
                              ),
                            ),
                    ),
                  ]),
                ),
              ),
              Expanded(
                  child: _LicenseText(selected, key: ValueKey(selected.name), version: widget.version, padding: const EdgeInsets.all(28))),
            ]),
          );
        }),
      );
}

class _NoMatch extends StatelessWidget {
  const _NoMatch();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(tr('No package matches'), textAlign: TextAlign.center, style: TextStyle(color: Palette(context).muted)),
      );
}

class _LicenseText extends StatelessWidget {
  final LicensePackage pk;
  final String? version;
  final EdgeInsets padding;
  final bool heading; // false when the header already names the package
  const _LicenseText(this.pk, {super.key, this.version, required this.padding, this.heading = true});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final own = pk.name == appName;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (heading) ...[
          Text(pk.name, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
        ],
        Text(
            own
                ? [if (version != null) tr('Version {version}', {'version': version}), tr('Copyright (C) 2026 Hon contributors'), tr('GNU GPL, version 3 or later')].join('  ·  ')
                : pk.count,
            style: text.bodyMedium?.copyWith(color: p.muted)),
      ]),
    );
    Widget para(LicensePart x) => Padding(
          padding: EdgeInsets.only(top: x.opens ? 10 : 2, left: x.indent * 18.0),
          child: Text(
            x.text,
            textAlign: x.centered ? TextAlign.center : TextAlign.start,
            style: x.centered ? text.bodyMedium?.copyWith(fontWeight: FontWeight.w700) : text.bodyMedium?.copyWith(height: 1.45),
          ),
        );
    // One item per paragraph, so long texts (the GPL, angle with 59 licenses) build lazily. One
    // card that tall also rendered with artifacts.
    final items = <Widget Function()>[() => head];
    for (final (n, t) in pk.texts.indexed) {
      final ps = licenseParagraphs(t);
      if (pk.texts.length > 1) {
        items.add(() => Padding(
              padding: EdgeInsets.fromLTRB(4, n == 0 ? 0 : 24, 4, 8),
              child: Text(tr('License {at} of {n}', {'at': n + 1, 'n': pk.texts.length}), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ));
      } else if (n > 0) {
        items.add(() => const SizedBox(height: 24));
      }
      for (final (i, x) in ps.indexed) {
        items.add(() => CardPiece(
              first: i == 0,
              last: i == ps.length - 1,
              child: Padding(padding: EdgeInsets.fromLTRB(18, i == 0 ? 8 : 0, 18, i == ps.length - 1 ? 18 : 0), child: para(x)),
            ));
      }
    }
    return SelectionArea(
      child: ListView.builder(
        padding: withBarRoom(context, padding),
        itemCount: items.length,
        itemBuilder: (_, i) => Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820), child: SizedBox(width: double.infinity, child: items[i]())),
        ),
      ),
    );
  }
}

/// A slice of a card, so one card can span many lazy list items: rounded on top for the first,
/// at the bottom for the last.
class CardPiece extends StatelessWidget {
  final bool first, last;
  final Widget child;
  const CardPiece({super.key, required this.first, required this.last, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), side = p.side;
    const r = Radius.circular(Radii.md);
    final radius = BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: radius,
        border: Border(top: first ? side : BorderSide.none, bottom: last ? side : BorderSide.none, left: side, right: side),
      ),
      child: ClipRRect(borderRadius: radius, child: Material(type: MaterialType.transparency, child: child)),
    );
  }
}
