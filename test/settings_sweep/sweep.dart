import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/change.dart';
import 'package:hon/core/settings.dart';
import 'package:material_ui/material_ui.dart';

import '../ui_audit_test.dart';

/// Instead of the audit's checks, finds on each page the audit visits which widget reads which
/// setting while it builds, then changes each of those settings: a widget that read it and was
/// not built again shows the old value.
class Sweep extends Audit {
  Sweep(super.t, super.c);

  /// Settings that the tour itself depends on (they move its pages around) or that would leave
  /// animations running. The app root watches them.
  static const skipped = {'ui.layout', 'ui.style', 'ui.language', 'theme.motion'};

  static Object? other(Opt o, Settings s) => switch (o.type) {
        SType.toggle => !s.b(o.key),
        SType.slider => s.d(o.key) == o.max ? o.min : o.max,
        SType.choice => o.choices.keys.where((k) => k != s.s(o.key)).firstOrNull,
        SType.text => '${s.s(o.key)}x',
        SType.color => s.i(o.key) == 0xFF2196F3 ? 0xFF4CAF50 : 0xFF2196F3,
      };

  /// Runs [f] noting which element read which setting: the element being built, or for a
  /// builder run during layout (LayoutBuilder), the element that owns that layout. Reads
  /// outside both (a scroll handler) belong to no element. Also gives the elements built.
  Future<(Map<String, Set<Element>>, Set<Element>)> watching(Future<void> Function() f) async {
    final readers = <String, Set<Element>>{}, built = <Element>{};
    Element? building;
    RenderObject? buildingIn; // the layout a build started in, if any
    debugOnRebuildDirtyWidget = (e, _) {
      built.add(building = e);
      buildingIn = RenderObject.debugActiveLayout;
    };
    Reads.spy = (store, key) {
      if (!identical(store, app.settings)) return;
      final layout = RenderObject.debugActiveLayout, creator = layout?.debugCreator;
      // In a layout, before any element started building in it: the layout's own builder.
      final e = layout != null && layout != buildingIn && creator is DebugCreator
          ? creator.element
          : t.binding.buildOwner!.debugBuilding
              ? building
              : null;
      if (e != null) (readers[key as String] ??= {}).add(e);
    };
    try {
      await f();
    } finally {
      debugOnRebuildDirtyWidget = null;
      Reads.spy = null;
    }
    return (readers, built);
  }

  Future<void> rebuildAll() async {
    void all(Element e) => e
      ..markNeedsBuild()
      ..visitChildren(all);
    t.binding.rootElement!.visitChildren(all);
    await t.pump();
  }

  Future<void> pumps() async {
    await t.pump();
    await t.pump();
  }

  /// Readers already seen to build again when their setting changed. The shell, its bars and
  /// the sidebar stay mounted from page to page, so most of a page's readers were checked on an
  /// earlier one.
  final passed = <(Element, String)>{};

  @override
  Future<void> check(String name, {bool targets = true}) async {
    page = name;
    await t.pump();
    var (readers, _) = await watching(rebuildAll);
    final done = <String>{};
    while (true) {
      final k = readers.keys.where((k) => !done.contains(k)).firstOrNull;
      if (k == null) break;
      done.add(k);
      final o = options.where((o) => o.key == k).firstOrNull;
      if (o == null || skipped.contains(k)) continue;
      // An earlier setting's change and change back can put new widgets in place of the ones
      // that read this one; those are the ones to check.
      if (readers[k]!.any((e) => !e.mounted)) (readers, _) = await watching(rebuildAll);
      final elements = (readers[k] ?? {}).where((e) => e.mounted && shown(e) && !passed.contains((e, k))).toList();
      if (elements.isEmpty) continue;
      final v = other(o, app.settings);
      if (v == null) continue;
      final was = app.settings.raw(k);
      app.settings.set(k, v);
      final (again, rebuilt) = await watching(pumps);
      final fresh = {...rebuilt, ...?again[k]};
      final stale = elements.where((e) => e.mounted && shown(e) && !fresh.contains(e)).toList();
      if (stale.isNotEmpty) add('$name: $k is read by ${stale.map(describe).toSet().join(', ')}, which did not build again when it changed');
      passed.addAll(elements.where((e) => fresh.contains(e)).map((e) => (e, k)));
      app.settings.set(k, was);
      await pumps();
    }
  }

  /// Pages not shown (other sections, pages under the reader) catch up when shown again.
  static bool shown(Element e) => TickerMode.getValuesNotifier(e).value.enabled;

  /// The widget and the screen it is part of.
  static String describe(Element e) {
    String? screen;
    e.visitAncestorElements((a) {
      final n = a.widget.runtimeType.toString();
      if (n.endsWith('Screen') || n.endsWith('Page') || n == 'Shell') {
        screen = n;
        return false;
      }
      return true;
    });
    return '${e.widget.toStringShort()} (in ${screen ?? 'the app'})';
  }

  @override
  Future<void> menusHere() async {}
}

/// [part] of the audit's tour, so a layout's parts run side by side.
void sweep(String config, String part, Future<void> Function(Audit) tour) => testWidgets('a setting reaches every widget that shows it: $config, $part', (t) async {
      await boot(t, configs.firstWhere((c) => c.name == config));
      final s = Sweep(t, configs.firstWhere((c) => c.name == config));
      await tour(s);
      expect(s.problems, isEmpty, reason: s.problems.join('\n'));
      await t.pumpWidget(const SizedBox());
      await settle(t, 1);
    }, timeout: const Timeout(Duration(minutes: 8)));
