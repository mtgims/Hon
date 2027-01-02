// Tours every section, settings page, a series page and every menu on them, in each layout
// Hon has, and checks what a user would trip over: overflow, cut-off labels, buttons without
// a name, touch targets too small to hit, text too faint to read, menus with unclear,
// repeated or badly cased entries, icons that mean two things.
//
// AUDIT_SHOTS=dir also saves a screenshot of every page and menu, to look over by eye.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/beside.dart' show PickedBody;
import 'package:hon/ui/chapter_filter_sheet.dart' show languageName;
import 'package:hon/ui/found_titles.dart';
import 'package:hon/ui/title_page.dart';
import 'package:hon/ui/tokens.dart';
import 'package:hon/ui/widgets.dart' show confirm;
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/chapter_browse.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/extensions/extensions.dart' show Installed, NeedsOk, PreviousVersion;
import 'package:hon/ui/empty_library.dart';
import 'package:hon/ui/first_start.dart';
import 'package:hon/ui/extensions_screen.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/reading_on.dart' show ReaderProblem;
import 'package:hon/ui/reader_chapters.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/best_versions.dart';
import 'package:image/image.dart' as img;
import 'package:hon/ui/browse.dart' hide languageName;
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/rules_table.dart' show RulePanel;
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_rules.dart';
import 'support/fake_camera.dart';
import 'support/local_files.dart' show cbz;
import 'support/fake_catalogue.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/ui/catalogue_screen.dart';
import 'package:hon/ui/catalogue_title_screen.dart';
import 'package:hon/core/work.dart';
import 'package:hon/platform/pick_files.dart' show testPick, testPickFile, testPickFolder;
import 'package:hon/ui/import_screen.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/library_folder.dart';
import 'package:hon/ui/lists.dart' show FavoritesScreen;
import 'package:hon/ui/library_top.dart' show LibraryTop;
import 'package:hon/core/library_move.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/sync_keys.dart' show LinkCode;
import 'package:hon/core/sync.dart' show Removes;
import 'package:hon/core/sync_link.dart' show LinkedDevice;
import 'package:hon/ui/sync_page.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart' show CameraPlatform;
import 'package:hon/ui/backup_screen.dart';
import 'package:hon/ui/mihon_screen.dart';
import 'package:hon/ui/move_screen.dart';
import 'support/fake_storage.dart';
import 'support/mihon_file.dart';

final shots = Platform.environment['AUDIT_SHOTS'];

/// Checks only the pages whose name matches; the tour still goes through all of them, on the way.
/// For tool/ui_check.sh, while a screen is being changed.
final only = switch (Platform.environment['AUDIT_ONLY']) { final p? => RegExp(p, caseSensitive: false), _ => null };
final _flutter = File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path;
final rootKey = GlobalKey();

class Site extends Source {
  @override
  String get id => 'site';
  @override
  String get name => 'Example site';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => true;
  @override
  bool get canEditFavorites => true;
  @override
  bool get hasAccountBlacklist => true;
  @override
  List<String> get languages => const ['english', 'japanese'];
  @override
  Map<String, String> get feeds => const {'': 'Latest', 'popular': 'Popular'};
  @override
  Map<String, String> get sorts => const {'': 'Newest first', 'top': 'Highest rated'};
  static final series = Gallery(
      source: 'site',
      id: 's',
      title: 'A long running series with a title that needs two lines',
      kind: 'series',
      tags: [for (final t in ['action', 'comedy', 'drama', 'school life']) Tag.parse('tag:$t')],
      chapters: [
        for (var i = 1; i <= 12; i++) Chapter(id: 'c$i', title: i == 2 ? 'The middle one' : '', number: i.toDouble(), pages: 18, posted: DateTime.utc(2026, i)),
      ]);
  static final long = Gallery(source: 'site', id: 'long', title: 'A very long series', kind: 'series', chapters: [
    for (var i = 1; i <= 1040; i++) Chapter(id: 'l$i', title: '', number: i.toDouble(), pages: 18),
  ]);
  static final bare = Gallery(source: 'site', id: 'bare', title: 'Announced', kind: 'series');
  static Gallery single(int i) => Gallery(source: 'site', id: '$i', title: i == 2 ? "The Swordmaster's Youngest Son" : 'Title number $i', pages: 20 + i, tags: [Tag.parse('tag:comedy')]);
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => ResultPage([series, for (var i = 0; i < 9; i++) single(i)]);
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async => ResultPage([for (var i = 0; i < 4; i++) single(i)]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g.id == bare.id ? bare : g.id == long.id ? long : g.id == 's' ? (g.chapter.isEmpty ? series : series.chapterOf(series.chapters.firstWhere((c) => c.id == g.chapter))) : single(int.parse(g.id));
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async => Uri.parse('http://127.0.0.1:9/$index');
  @override
  Uri webUrl(Gallery g) => Uri.parse('https://example.org/${g.id}');
  @override
  Gallery? parseLink(String text) => null;
}

/// Finds nothing.
class Empty extends Site {
  Empty(this.id);
  @override
  final String id;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => ResultPage(const []);
}

/// The same series as [Site] with fewer chapters, for the all-sources search's best versions.
class OtherSite extends Site {
  @override
  String get id => 'other';
  @override
  String get name => 'Another site';
  static final copy = Gallery(
      source: 'other',
      id: 's',
      title: Site.series.title,
      kind: 'series',
      chapters: [for (var i = 1; i <= 14; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 18, posted: DateTime.utc(2026, 1, i))]);
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => ResultPage([copy]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => copy;
}

/// [Site.series] on one more source, with [has] chapters whose pages are [px] wide on [server]
/// (0: they don't load). Its series page comes once [gate] opens.
class Mirror extends OtherSite {
  Mirror(this.id, this.name, this.has, this.px, this.server, {this.gate, this.lang = 'en'});
  final String lang;
  @override
  final String id, name;
  final List<int> has;
  final int px;
  final HttpServer server;
  final Completer<void>? gate;

  static List<int> upTo(int n, {Set<int> skip = const {}}) => [for (var i = 1; i <= n; i++) if (!skip.contains(i)) i];

  Gallery get _found => Gallery(source: id, id: 's', title: Site.series.title, kind: 'series');
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => ResultPage([_found]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    await gate?.future;
    return _found..chapters.addAll([for (final i in has) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 18, language: lang, posted: DateTime.utc(2025, 1, 1 + i))]);
  }

  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async => Uri.parse('http://127.0.0.1:${server.port}/$px');

  /// Answers `/900` with the start of a PNG that wide.
  static Future<HttpServer> serve() async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((r) async {
      final w = int.parse(r.uri.pathSegments.single);
      w == 0 ? r.response.statusCode = 404 : r.response.add(img.encodePng(img.Image(width: w, height: w + 1)));
      await r.response.close();
    });
    return server;
  }
}

/// [scale] is Settings › Appearance › App size.
/// [lang] is Settings › Appearance › Language.
/// [bold] is the system's bold text (Android's Accessibility › Bold text, iOS's Bold Text).
typedef Config = ({String name, Size size, double dpr, String layout, String style, String theme, double text, double scale, String lang, bool bold});

const configs = <Config>[
  (name: 'desktop-1400', size: Size(1400, 860), dpr: 1, layout: 'desktop', style: 'auto', theme: 'dark', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'desktop-940-light', size: Size(940, 760), dpr: 1, layout: 'desktop', style: 'auto', theme: 'light', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'desktop-640', size: Size(640, 760), dpr: 1, layout: 'desktop', style: 'auto', theme: 'dark', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'android', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'dark', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'android-light-large-text', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'light', text: 1.3, scale: 1, lang: 'en', bold: false),
  (name: 'ios', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'ios', theme: 'dark', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'tablet', size: Size(1024, 1366), dpr: 1, layout: 'touch', style: 'ios', theme: 'light', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'tablet-landscape', size: Size(1366, 1024), dpr: 1, layout: 'touch', style: 'ios', theme: 'dark', text: 1, scale: 1, lang: 'en', bold: false),
  (name: 'android-app-size-150', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'dark', text: 1, scale: 1.5, lang: 'en', bold: false),
  // Spanish runs longer than English.
  (name: 'android-es', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'dark', text: 1, scale: 1, lang: 'es-419', bold: false),
  (name: 'android-es-light-large-text', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'light', text: 1.3, scale: 1, lang: 'es-419', bold: false),
  // Bold text draws wider than the same text measured without it.
  (name: 'android-bold-large-text', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'material', theme: 'dark', text: 1.3, scale: 1, lang: 'en', bold: true),
  (name: 'ios-es-ES', size: Size(390, 844), dpr: 2, layout: 'touch', style: 'ios', theme: 'dark', text: 1, scale: 1, lang: 'es-ES', bold: false),
  (name: 'desktop-940-es', size: Size(940, 760), dpr: 1, layout: 'desktop', style: 'auto', theme: 'dark', text: 1, scale: 1, lang: 'es-419', bold: false),
];

Future<void> settle(WidgetTester t, [int n = 4]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

class Audit {
  final WidgetTester t;
  final Config c;
  final problems = <String>[];
  final menus = <String, List<MenuAct>>{};
  String page = '';
  Audit(this.t, this.c);

  bool get touch => c.layout == 'touch';
  bool get _wanted => only?.hasMatch(page) ?? true;
  int checked = 0;

  void add(String what) {
    final p = '[${c.name}] $page: $what';
    if (!problems.contains(p)) problems.add(p);
  }

  void errors() {
    for (Object? e = t.takeException(); e != null; e = t.takeException()) {
      add('error: ${'$e'.split('\n').take(2).join(' ')}');
    }
  }

  Future<void> shot(String name) async {
    if (shots == null || !(only?.hasMatch(name) ?? true)) return;
    await t.runAsync(() async {
      final ro = rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await ro.toImage(pixelRatio: c.dpr);
      final b = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('$shots/${c.name}/${name.replaceAll(RegExp(r'[^\w-]+'), '_')}.png')..createSync(recursive: true);
      f.writeAsBytesSync(b!.buffer.asUint8List());
    });
  }

  Iterable<Element> visible(Type type) => find.byType(type).hitTestable(at: Alignment.center).evaluate();

  /// Everything a person can see and touch on this page.
  /// [targets] off for a page caught mid-scroll: rows cut by the screen's edge and buttons
  /// half slid in measure small though they aren't.
  Future<void> check(String name, {bool targets = true}) async {
    page = name;
    await settle(t, 2);
    errors();
    if (!_wanted) return;
    checked++;
    if (!touch && find.byType(BottomSheet).evaluate().isNotEmpty) add("a phone's sheet on a computer");
    await shot(name);
    _texts();
    _buttons();
    _gaps();
    for (final g in [labeledTapTargetGuideline, if (touch && targets) c.style == 'ios' ? iOSTapTargetGuideline : androidTapTargetGuideline]) {
      final r = await g.evaluate(t);
      if (!r.passed) {
        for (final l in r.reason!.split('\n').where((l) => l.trim().isNotEmpty && !l.contains('See also'))) {
          // Selectable text answers long presses; it isn't a button.
          if (l.contains('isReadOnly')) continue;
          add('${g == labeledTapTargetGuideline ? 'no name' : 'small target'}: ${_node(l)}');
        }
      }
    }
    final contrast = await textContrastGuideline.evaluate(t);
    if (!contrast.passed) {
      final lines = contrast.reason!.split('\n');
      for (final (i, l) in lines.indexed) {
        // Under about 2:1 it measured the wrong pixels (text it found no glyphs of), not faint text.
        final found = double.tryParse(RegExp(r'found ([\d.]+)').firstMatch(l)?.group(1) ?? '');
        // Flutter's check finds the text by its label: when another visible text reads the same, or
        // a bar covers it, it measures the wrong pixels. _texts() still checks its colours.
        final label = RegExp(r'label: "([^"]*)"').firstMatch(i > 0 ? lines[i - 1] : '')?.group(1);
        if (label != null) {
          final shown = find.text(label).hitTestable().evaluate().toList();
          if (shown.length != 1) continue;
          final box = shown.single.renderObject! as RenderBox;
          final screen = Offset.zero & t.view.physicalSize / t.view.devicePixelRatio;
          final r = box.localToGlobal(Offset.zero) & box.size;
          if (screen.intersect(r) != r) continue; // cut by the screen's edge
          // The measurement can be somewhere the text isn't.
          final at = RegExp(r'Rect\.fromLTRB\(([^)]*)\)').firstMatch(lines[i - 1])?.group(1)?.split(',').map((v) => double.parse(v.trim())).toList();
          if (at != null && at.length == 4 && !Rect.fromLTRB(at[0], at[1], at[2], at[3]).overlaps(r)) continue;
        }
        if (l.startsWith('Expected contrast') && (found ?? 0) >= 2) add('faint text: ${_node(lines[i - 1])} ${l.replaceFirst('Expected contrast ratio of at least ', 'needs ')}');
      }
    }
  }

  static String _node(String l) {
    final rect = RegExp(r'Rect\.fromLTRB\(([^)]*)\)').firstMatch(l)?.group(1) ?? '';
    final label = RegExp(r'label: "([^"]{0,60})').firstMatch(l)?.group(1);
    final size = RegExp(r'but found (Size\([^)]*\))').firstMatch(l)?.group(1);
    final flags = l.contains('hasToggledState') ? ' switch' : l.contains('isButton') ? ' button' : '';
    return '${label == null ? 'unnamed' : '"$label"'}$flags at ($rect)${size == null ? '' : ' $size'}';
  }

  /// Filled controls next to each other (a search field and its pills, two buttons) either
  /// touch, as one group, or keep [Gaps.min] apart; less reads as a mistake.
  void _gaps() {
    final screen = Offset.zero & t.view.physicalSize / t.view.devicePixelRatio;
    final boxes = <(Rect, String, RenderObject)>[];
    // Boxes are as drawn, sizes and gaps as laid out: App size scales the one from the other.
    final k = app.settings.d('theme.uiScale');
    // Material's segments are laid out as high as a touch reaches, and painted without that margin.
    void visit(RenderObject r, [double margin = 0]) {
      if ('${r.runtimeType}'.startsWith('_RenderSegmentedButton')) margin = (r as dynamic).tapTargetVerticalPadding as double;
      if (r is RenderBox && r.attached && r.hasSize && _filled(r)) {
        final all = _drawn(r);
        final box = Rect.fromLTRB(all.left, all.top + margin * k / 2, all.right, all.bottom - margin * k / 2);
        if (box.height >= 32 * k && box.height <= 72 * k && screen.intersect(box) == box && box.width < screen.width - 1 && _shown(r, box)) {
          boxes.add((box, _label(r), r));
        }
      }
      r.visitChildren((c) => visit(c, margin));
    }
    for (final v in t.binding.renderViews) {
      visit(v);
    }
    // A text field paints its fill itself.
    for (final e in find.byWidgetPredicate((w) => w is InputDecorator && w.decoration.filled == true && (w.decoration.fillColor?.a ?? 1) > .05).evaluate()) {
      final r = e.renderObject;
      if (r is! RenderBox || !r.attached || !r.hasSize) continue;
      final box = _drawn(r);
      if (box.height >= 32 * k && box.height <= 72 * k && screen.intersect(box) == box && _shown(r, box)) boxes.add((box, '"field"', r));
    }
    // Rows of one settings group are Expressive's tiles, Gaps.tile apart: one list, not controls.
    final tiles = [
      for (final e in find.byType(SettingsTile).evaluate())
        if (e.renderObject case final RenderBox r when r.attached && r.hasSize) _drawn(r),
    ];
    bool tile(Rect b) => tiles.any((r) => (r.left - b.left).abs() < .5 && (r.right - b.right).abs() < .5 && r.top <= b.top + .5 && b.bottom <= r.bottom + .5);
    // What scrolls passes behind a floating button and the shell's bottom bar at any distance.
    final floating = {for (final e in find.byWidgetPredicate((w) => w is FloatingActionButton || w is HidingBar || w is TitleButtons && w.floating).evaluate()) e.renderObject};
    bool floats(RenderObject? r) => r != null && (floating.contains(r) || floats(r.parent));
    bool passes(RenderObject a, RenderObject b) => floats(a) && !floats(b) && RenderAbstractViewport.maybeOf(b) != null;
    for (final (a, an, ar) in boxes) {
      for (final (b, bn, br) in boxes) {
        if (identical(a, b) || a.overlaps(b) || passes(ar, br) || passes(br, ar)) continue;
        if (tile(a) && tile(b) && ((b.top - a.bottom - Gaps.tile * k).abs() < .5 || (a.top - b.bottom - Gaps.tile * k).abs() < .5)) continue;
        final across = a.left < b.right && b.left < a.right, along = a.top < b.bottom && b.top < a.bottom;
        final gap = across && b.top >= a.bottom ? (b.top - a.bottom) / k : along && b.left >= a.right ? (b.left - a.right) / k : null;
        if (gap != null && gap > .5 && gap < Gaps.min - .5) add('too close (${gap.toStringAsFixed(1)} apart): $an and $bn');
      }
    }
  }

  static Rect _drawn(RenderBox r) => MatrixUtils.transformRect(r.getTransformTo(null), Offset.zero & r.size);

  /// Neither end of [box] is under a bar floating over the page.
  bool _shown(RenderObject r, Rect box) => [box.topCenter + const Offset(0, 1), box.center, box.bottomCenter - const Offset(0, 1)].every((at) => _onTop(r, at));

  /// Not on a page kept offstage or covered by another.
  bool _onTop(RenderObject r, Offset at) {
    final hit = HitTestResult();
    t.binding.hitTestInView(hit, at, t.view.viewId);
    return hit.path.any((e) => identical(e.target, r));
  }

  static bool _filled(RenderObject r) => switch (r) {
        RenderPhysicalShape(:final color) || RenderPhysicalModel(:final color) => color.a > .05,
        RenderDecoratedBox(:final decoration) => switch (decoration) {
            BoxDecoration(:final color?) || ShapeDecoration(:final color?) => color.a > .05,
            _ => false,
          },
        _ => false,
      };

  static String _label(RenderObject r) {
    String? s;
    void find(RenderObject o) {
      if (s != null) return;
      if (o is RenderParagraph) {
        s = o.text.toPlainText();
        return;
      }
      if (o is RenderEditable) {
        s = 'field';
        return;
      }
      o.visitChildren(find);
    }
    find(r);
    return '"${s ?? 'box'}"';
  }

  void _texts() {
    for (final e in find.byType(RichText).evaluate()) {
      final r = e.renderObject;
      if (r is! RenderParagraph || !r.attached || !r.hasSize) continue;
      final s = r.text.toPlainText();
      // A label squeezed into a column a word wide: nothing is cut, but it reads one word per line.
      final words = s.trim().split(RegExp(r'\s+')).length;
      if (words >= 3) {
        final lines = (TextPainter(text: r.text, textDirection: r.textDirection, textScaler: r.textScaler, maxLines: r.maxLines)
              ..layout(maxWidth: r.size.width))
            .computeLineMetrics()
            .length;
        if (lines >= 3 && words <= lines * 1.2) add('squeezed to a word per line: "$s"');
      }
      if (r.textSize.height > r.size.height + 1 && s.trim().isNotEmpty) add('cut off at its top or bottom: "$s"');
      if (_brokenWord(r, e) case final w?) add('a word broken across lines: "$w" in "$s"');
      if (!r.didExceedMaxLines || s.length > 32) continue;
      // Titles of galleries and of pages in the top bar may be cut; labels may not. The name of a
      // feed or a saved search is the user's, and its tooltip has all of it.
      if (find.ancestor(of: find.byElementPredicate((x) => x == e), matching: find.byWidgetPredicate((w) => w is TitleText || w is GalleryCard || w is LibraryTop || w is CatalogueTile || w is NavigationToolbar || w is SideItem && w.tooltip != null)).evaluate().isNotEmpty) {
        continue;
      }
      add('cut off: "$s"');
    }
  }

  /// A word of a label split across two lines, as when its box was sized by text measured
  /// without what the screen draws it with. Scripts written without spaces are left out.
  String? _brokenWord(RenderParagraph r, Element e) {
    final s = r.text.toPlainText();
    if (s.length > 80 || !s.contains(_letter)) return null;
    if (e.findAncestorWidgetOfExactType<NavigationToolbar>() != null) return null;
    final painter = TextPainter(
        text: r.text, textDirection: r.textDirection, textScaler: r.textScaler, maxLines: r.maxLines, locale: r.locale, strutStyle: r.strutStyle, textWidthBasis: r.textWidthBasis, textHeightBehavior: r.textHeightBehavior)
      ..layout(maxWidth: r.size.width);
    if (painter.computeLineMetrics().length < 2) return null;
    double top(int i) => painter.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1)).first.top;
    for (var i = 1; i < s.length; i++) {
      if (!_letter.hasMatch(s[i - 1]) || !_letter.hasMatch(s[i])) continue;
      if (painter.getBoxesForSelection(TextSelection(baseOffset: i - 1, extentOffset: i)).isEmpty || painter.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1)).isEmpty) continue;
      if (top(i) > top(i - 1)) return s.substring(s.lastIndexOf(RegExp(r'\s'), i) + 1).split(RegExp(r'\s')).first;
    }
    return null;
  }

  static final _letter = RegExp(r'[\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}]', unicode: true);

  void _buttons() {
    final seen = <String, IconData?>{};
    for (final e in find.byType(IconButton).evaluate()) {
      final b = e.widget as IconButton;
      if (b.onPressed == null) continue;
      final ro = e.renderObject;
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;
      final icon = b.icon is Icon ? (b.icon as Icon).icon : null;
      if (b.tooltip == null || b.tooltip!.trim().isEmpty) {
        add('icon button without a tooltip (${icon?.codePoint.toRadixString(16)})');
        continue;
      }
      for (final w in wordingProblems(b.tooltip!)) {
        add('tooltip "${b.tooltip}": $w');
      }
      final before = seen[b.tooltip!];
      if (seen.containsKey(b.tooltip!) && before != icon) add('two buttons named "${b.tooltip}" with different icons');
      seen[b.tooltip!] = icon;
    }
    // One button twice in the top bar (a scrolled page's compact copies beside its own).
    final top = <String>[];
    for (final e in find.byType(IconButton).hitTestable().evaluate()) {
      final b = e.widget as IconButton, ro = e.renderObject;
      if (b.tooltip == null || ro is! RenderBox || ro.localToGlobal(Offset.zero).dy > 120 + MediaQuery.paddingOf(e).top) continue;
      if (top.contains(b.tooltip)) add('"${b.tooltip}" twice in the top bar');
      top.add(b.tooltip!);
    }
    for (final e in find.byType(Section).evaluate()) {
      final s = e.widget as Section;
      if (s.title != null) {
        for (final w in wordingProblems(s.title!)) {
          add('section "${s.title}": $w');
        }
      }
    }
    for (final e in find.byType(FieldRow).evaluate()) {
      final f = e.widget as FieldRow;
      for (final w in wordingProblems(f.title)) {
        add('row "${f.title}": $w');
      }
    }
  }

  /// Opens each menu button on the page, checks the menu and closes it again.
  Future<void> menusHere() async {
    if (!_wanted) return;
    final owner = page;
    final buttons = find.byType(MenuButton).hitTestable().evaluate().toList();
    for (var i = 0; i < buttons.length; i++) {
      final f = find.byType(MenuButton).hitTestable();
      if (f.evaluate().length <= i) break;
      final m = f.evaluate().elementAt(i).widget as MenuButton;
      List<MenuAct>? items;
      debugMenuShown = (x) => items = x;
      await t.tap(f.at(i), warnIfMissed: false);
      await settle(t, 2);
      debugMenuShown = null;
      page = '$owner › ${m.tooltip}';
      errors();
      if (items == null) {
        add('menu button did not open a menu');
      } else {
        menus['$owner › ${m.tooltip}'] = items!;
        for (final w in menuProblems(items!)) {
          add(w);
        }
        await shot(page);
        _texts();
        final r = await labeledTapTargetGuideline.evaluate(t);
        if (!r.passed) add('menu: ${r.reason}');
      }
      await close();
      page = owner;
    }
  }

  Future<void> close() async {
    for (var n = 0; n < 3 && nav.popups.count.value > 0; n++) {
      final root = t.state<NavigatorState>(find.byType(Navigator).first);
      root.pop();
      await settle(t, 2);
    }
  }
}

Future<Audit> boot(WidgetTester t, Config c) async {
  t.view.physicalSize = c.size * c.dpr;
  t.view.devicePixelRatio = c.dpr;
  t.platformDispatcher.textScaleFactorTestValue = c.text;
  t.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(boldText: c.bold);
  // Tests draw shadows as solid outlines unless told otherwise.
  debugDisableShadows = false;
  addTearDown(() => debugDisableShadows = true);
  addTearDown(t.view.reset);
  addTearDown(() => setLanguage('en'));
  addTearDown(t.platformDispatcher.clearAllTestValues);
  late Directory d;
  await t.runAsync(() async {
    final fonts = '$_flutter/bin/cache/artifacts/material_fonts';
    Future<ByteData> f(String p) async => ByteData.sublistView(await File(p).readAsBytes());
    final roboto = FontLoader('Roboto');
    for (final w in ['Regular', 'Medium', 'Bold']) {
      roboto.addFont(f('$fonts/Roboto-$w.ttf'));
    }
    await roboto.load();
    await (FontLoader('MaterialIcons')..addFont(f('$fonts/MaterialIcons-Regular.otf'))).load();
    d = await Directory.systemTemp.createTemp('hon-audit');
    App.testCatalogue = (_) => memoryCatalogue(titles: [...sampleTitles, const FakeTitle(7, 'A series of small storms')], similar: sampleTitles);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false,
        storage: c.layout == 'touch' ? FakeStorage(d, home: '/storage/emulated/0/Hon') : null);
    await drawPages(d);
  });
  addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
  app.settings
    ..set('ui.layout', c.layout)
    ..set('ui.style', c.style)
    ..set('theme.mode', c.theme)
    ..set('theme.motion', 'off')
    ..set('theme.font', 'Roboto')
    ..set('theme.uiScale', c.scale)
    ..set('ui.language', c.lang);
  app.settings.nav = [...sections.keys];
  app.sources['site'] = Site();
  final items = [
    for (var i = 0; i < 8; i++)
      LibraryItem(Site.single(i), '${d.path}/lib/$i', DateTime(2026, 1, i + 1)),
  ];
  app.library
    ..items = items
    ..byKey = {for (final i in items) i.gallery.key: i};
  final reading = app.shelf.addCategory('Reading');
  app.shelf.addCategory('Plan to read');
  app.shelf.addAll([Site.series, for (final i in items.take(5)) i.gallery]);
  app.shelf.setCategories([Site.series.key], [reading.id]);
  for (final i in items.take(3)) {
    app.history.record(i.gallery, 4);
  }
  nav.libraryTab.value = Shelf.allId;
  await t.pumpWidget(RepaintBoundary(key: rootKey, child: const ReaderApp()));
  await settle(t);
  return Audit(t, c);
}

Future<void> importMihon(Audit a) async {
  final t = a.t, settings = nav.keys['settings']!;
  openSettings('Backup and reset');
  await settle(t, 6);
  testPickFile = () async => mihonFile([
        for (final (i, x) in ['Tower of Dawn', 'The Long Road Home', 'Quiet Harbor'].indexed)
          mihonTitle(x, source: 7 + i, categories: [0], chapters: [mihonCh(1, read: true, at: 1762000000000), mihonCh(2)]),
        mihonTitle('Only read there', favorite: false),
      ], categories: ['Reading now'], sources: {7: 'Site', 8: 'Another site with a long name', 9: 'Harbor'});
  // hon.db and the file are read outside the fake clock.
  Future<void> wait() async {
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  unawaited(openMihonImport(settings.currentContext!));
  await settle(t, 6);
  await a.check('Settings › import from Mihon');
  await t.tap(find.text(tr('Choose a backup…')));
  await wait();
  await a.check('Settings › import from Mihon › what it holds');
  await t.tap(find.text(plural(3, 'Import 1 title', 'Import {n} titles')));
  await wait();
  await a.check('Settings › import from Mihon › imported');
  await t.tap(find.text(tr('Undo the last import…')));
  await wait();
  await a.check('Settings › import from Mihon › undo');
  await t.tap(find.text(plural(3, 'Remove 1 title', 'Remove {n} titles')));
  await wait();
  expect(app.shelf.entries.keys.where((k) => k.startsWith('mihon/')), isEmpty);
  testPickFile = null;
  settings.currentState!.pop();
  await settle(t);
  final undone = find.text(tr('Mihon import'));
  await t.ensureVisible(undone);
  // The message that they left goes first.
  await t.pump(const Duration(seconds: 10));
  await settle(t);
  await a.check('Settings › Backup and reset › an undone import', targets: false);
  await t.tap(undone);
  await settle(t);
  await a.check('Settings › Backup and reset › bring it back');
  await t.tap(find.text(tr('Cancel')).last);
  await settle(t);
  nav.go('library');
  await settle(t);
}

/// A backup with extensions no repo here has: what it holds, both ways in, how it went and going
/// back; then automatic backups with their folder, and with it gone.
Future<void> fullBackup(Audit a) async {
  final t = a.t, settings = nav.keys['settings']!;
  // hon.db, the file and the repo are outside the fake clock.
  Future<void> wait() async {
    for (var i = 0; i < 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // Nothing listens there.
  const repo = 'http://127.0.0.1:9/index.json';
  final j = jsonDecode(utf8.decode(gzip.decode((await t.runAsync(app.backups.make))!))) as Map;
  j['extensions'] = {
    'repos': [{'url': repo, 'name': 'Extensions', 'keys': <String>[]}],
    'installed': [for (final n in ['Moonlight', 'Paper lantern', 'Quiet harbor scans']) {'id': n.toLowerCase(), 'name': n, 'repo': repo}],
  };
  final file = gzip.encode(utf8.encode(jsonEncode(j))) as Uint8List;
  openSettings('Backup and reset');
  await settle(t, 6);
  testPickFile = () async => file;
  unawaited(importBackup(settings.currentContext!));
  await wait();
  await a.check('Settings › import a full backup');
  await t.tap(find.text(tr("Replace what's here")));
  await settle(t);
  await t.tap(find.text(tr("Add to what's here")));
  await settle(t);
  await t.tap(find.text(tr('Add')).last);
  await wait();
  expect(find.text('Paper lantern'), findsOneWidget);
  await a.check('Settings › import a full backup › imported');
  testPickFile = null;
  settings.currentState!.pop();
  await settle(t);
  app.extensions.removeRepo(repo);
  nav.go('library');
  await settle(t);

  final to = Directory.systemTemp.createTempSync('b');
  // Turning them on asks for the folder at once: backed out of first.
  testPickFolder = () async => null;
  final phone = app.folder.storage as FakeStorage?, allowed = phone?.isAllowed ?? false;
  openSettings('Backup and reset');
  await settle(t, 6);
  app.settings.set('backup.every', '24');
  await settle(t, 6);
  await t.ensureVisible(find.text(tr('Choose a folder…')));
  await settle(t);
  await a.check('Settings › Backup and reset › automatic, no folder', targets: false);
  testPickFolder = () async => to.path;
  phone?.picks = to.path;
  await t.tap(find.text(tr('Choose a folder…')));
  await wait();
  expect(to.listSync(), hasLength(1));
  await a.check('Settings › Backup and reset › automatic', targets: false);
  to.deleteSync(recursive: true);
  app.autoBackup.show(error: '${FolderGone(to.path)}');
  await settle(t);
  await a.check('Settings › Backup and reset › automatic, folder gone', targets: false);
  testPickFolder = null;
  phone
    ?..picks = null
    ..isAllowed = allowed;
  app.settings.set('backup.every', null);
  await settle(t);
  nav.go('library');
  await settle(t);
}

/// The library's titles from [Site] moved to another source: picking it, what was found there with
/// each kind of doubt, choosing by hand, and the library's banner.
Future<void> moveLibrary(Audit a) async {
  final t = a.t;
  Gallery at(String source, int i, String title, int chapters) => Gallery(
      source: source, id: 'm$i', title: title, kind: 'series',
      chapters: [for (var n = 1; n <= chapters; n++) Chapter(id: 'c$n', title: '', number: n.toDouble())]);
  final mine = [
    at('Old site', 1, 'The lighthouse keeper who never slept', 120),
    at('Old site', 2, 'Paper boats', 48),
    at('Old site', 3, 'Second summer', 30),
    at('Old site', 4, 'Nowhere to be found', 12),
  ];
  final before = {...app.shelf.entries};
  app.sources['moved'] = Pages('moved', 'Moonlight', [
    at('moved', 1, 'The lighthouse keeper who never slept', 131),
    at('moved', 2, 'Paper boats', 12),
    at('moved', 3, 'Second summer', 30),
  ]);
  app.shelf.addAll(mine);
  final library = nav.keys['library']!;
  final quality = app.settings.b('versions.quality');
  app.settings.set('versions.quality', false);
  unawaited(openMigrate(library.currentContext!));
  await settle(t, 4);
  await a.check('Library › migrate library');
  library.currentState!.pop();
  await settle(t);
  unawaited(openLibraryMove(library.currentContext!, titles: mine));
  final m = app.libraryMove.value!;
  await settle(t, 8);
  expect([for (final s in const [MoveState.ready, MoveState.check, MoveState.missing]) m.group(s).length], [2, 1, 1]);
  await a.check('Library › migrate library › found');
  await a.menusHere();
  for (final (label, name) in [(tr('To check'), 'to check'), (tr('Not found'), 'not found')]) {
    await t.ensureVisible(find.textContaining('$label  '));
    await settle(t);
    await t.tap(find.textContaining('$label  '));
    await settle(t);
    await a.check('Library › migrate library › $name');
  }
  await t.tap(find.byTooltip(tr('Choose another…')).last);
  await settle(t, 6);
  await a.check('Library › migrate library › choose');
  library.currentState!.pop();
  await settle(t);
  library.currentState!.pop();
  await settle(t);
  await a.check('Library › titles to move');
  app.endMove();
  app.sources.remove('moved');
  app.settings.set('versions.quality', quality);
  for (final g in mine) {
    app.shelf.remove(g.seriesKey);
  }
  expect(app.shelf.entries.keys, before.keys);
  await settle(t);
}

/// Linking, and the devices once linked: fine, failing, and asking about titles removed there.
Future<void> syncDevices(Audit a) async {
  final t = a.t;
  app.settings.set('sync.name', 'Desk');
  app.sync.connect = (_) => Completer<WebSocket>().future;
  openSettings('Sync');
  await settle(t);
  final settings = nav.keys['settings']!;
  await t.tap(find.text(tr('Show a code')));
  await settle(t, 6);
  await a.check('Settings › Sync › show a code');
  settings.currentState!.pop();
  await settle(t, 6);
  final cameras = CameraPlatform.instance, camera = FakeCamera();
  CameraPlatform.instance = camera;
  await t.tap(find.text(tr('Scan a code')));
  await settle(t, 6);
  await a.check('Settings › Sync › scan a code');
  settings.currentState!.pop();
  await settle(t, 6);
  camera.refuses = 'CameraAccessDenied';
  await t.tap(find.text(tr('Scan a code')));
  await settle(t, 6);
  await a.check('Settings › Sync › scan without permission');
  settings.currentState!.pop();
  await settle(t, 6);
  CameraPlatform.instance = cameras;
  await t.tap(find.text(tr('Enter a code…')));
  await settle(t);
  await a.check('Settings › Sync › enter a code');
  await t.tap(find.text(tr('Cancel')).last);
  await settle(t);
  unawaited(settings.currentState!.push(MaterialPageRoute<void>(builder: (_) => EnterCodeScreen(LinkCode.random()))));
  await settle(t, 6);
  await a.check('Settings › Sync › waiting for the other device');
  await t.tap(find.text(tr('Enter an address…')));
  await settle(t);
  await a.check('Settings › Sync › enter an address');
  await t.tap(find.text(tr('Cancel')).last);
  await settle(t);
  settings.currentState!.pop();
  await settle(t, 6);
  final now = DateTime.now();
  LinkedDevice d(String name, {Removes? removes, bool getting = false, bool near = false}) => (public: name, name: name, at: getting ? null : now.subtract(const Duration(minutes: 3)), removes: removes, getting: getting, near: near);
  app.sync.show((devices: [d('Phone', near: true), d('The old tablet in the living room', getting: true)], leftAt: now, failure: null));
  await settle(t);
  await a.check('Settings › Sync › linked');
  await a.menusHere();
  app.secrets.problem = tr('no keyring is running');
  app.sync.show((devices: [d('Phone', removes: (titles: 214, rules: 40, extensions: 0))], leftAt: now, failure: const RelaysFailed('nos.lol: no answer')));
  await settle(t);
  await a.check('Settings › Sync › failing, and titles removed elsewhere');
  await t.ensureVisible(find.text(tr('Stop syncing…')));
  await settle(t);
  await t.tap(find.text(tr('Stop syncing…')));
  await settle(t);
  await a.check('Settings › Sync › stop');
  await t.tap(find.text(tr('Cancel')).last);
  await settle(t);
  app.sync.show((devices: [d('Phone')], leftAt: now, failure: null));
  app.sync.extensions.show(installing: (3, 12), asks: const [(id: 'a', name: 'The quiet reading corner')]);
  await settle(t);
  await Scrollable.ensureVisible(t.element(find.text(tr('Uninstall here too'))), alignment: 0.5);
  await settle(t);
  await a.check('Settings › Sync › extensions installing, and one uninstalled elsewhere');
  app.sync.extensions.show(notHere: [(id: 'a', name: 'Moon Library', why: tr('No repo has it')), (id: 'b', name: 'The quiet reading corner', why: 'Community repo: The server answered 503')]);
  await settle(t);
  final missing = find.text(plural(2, '1 extension isn’t on this device', '{n} extensions aren’t on this device'));
  await Scrollable.ensureVisible(t.element(missing), alignment: 0.5);
  await settle(t);
  await a.check('Settings › Sync › extensions not on this device');
  await t.tap(missing);
  await settle(t, 6);
  await a.check('Settings › Sync › the extensions not on this device');
  settings.currentState!.pop();
  await settle(t, 6);
  app.sync.extensions.show();
  app.sync.show(null);
  app.secrets.dismissProblem();
  // The relays asked for a code give up.
  await t.pump(const Duration(seconds: 20));
  nav.settingsCategory.value = null;
  nav.go('library');
  await settle(t);
}

/// A site with [pages].
/// A source that went away: its titles couldn't be checked for new chapters.
class Gone extends Pages {
  Gone(List<Gallery> pages) : super('gone', 'Scans of the Northern Lighthouse', pages);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => throw SourceException('Connection refused', code: g.id == '2' ? 'notFound' : null);
}

/// The titles a check for new chapters got no answer for.
Future<void> unchecked(Audit a) async {
  final t = a.t, before = {...app.shelf.entries.keys};
  final titles = [
    for (final (i, title) in const ['The lighthouse keeper who never slept and the ship that came back', 'Paper boats', 'Second summer'].indexed)
      Gallery(source: 'gone', id: '${i + 1}', title: title, kind: 'series'),
  ];
  app.sources['gone'] = Gone(titles);
  app.shelf.addAll(titles);
  await app.checkUpdates(keys: {for (final g in titles) g.seriesKey});
  await settle(t);
  await a.check("Updates, with titles that couldn't be checked");
  await t.tap(find.textContaining(plural(3, "1 title couldn't be checked", "{n} titles couldn't be checked")).hitTestable().first);
  await settle(t);
  await a.check("Updates › couldn't be checked");
  nav.keys['updates']!.currentState!.pop();
  for (final k in [...app.shelf.entries.keys]) {
    if (!before.contains(k)) app.shelf.remove(k);
  }
  app.sources.remove('gone');
  await settle(t);
}

/// A title whose site suddenly sends two of its chapters.
Future<void> doubted(Audit a) async {
  final t = a.t;
  Gallery upTo(int n) => Gallery(source: 'cut', id: '1', title: 'Paper boats', kind: 'series', chapters: [
        for (var i = 1; i <= n; i++) Chapter(id: '$i', title: '', number: i.toDouble()),
      ]);
  app.sources['cut'] = Pages('cut', 'Scans of the Northern Lighthouse', [upTo(2)]);
  app.shelf.add(upTo(1513));
  nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(app.shelf['cut:1']!.gallery)));
  await settle(t, 6);
  expect(find.text(tr('Use it anyway')), findsOneWidget);
  expect(find.text(tr('No chapters yet'), skipOffstage: false), findsNothing);
  await a.check('Series page › most chapters missing');
  nav.keys['library']!.currentState!.pop();
  await settle(t);
  app.shelf.remove('cut:1');
  app.sources.remove('cut');
  await settle(t);
}

class Pages extends Site {
  Pages(this.id, this.name, this.pages);
  @override
  final String id, name;
  final List<Gallery> pages;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async =>
      ResultPage([for (final g in pages) if (g.title == q.text || q.text == 'Nowhere to be found' && g.id == 'm3') g]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => pages.firstWhere((p) => p.id == g.id);
}

/// Best versions, Compare sources and a catalogue title, with [Site.series] on
/// nine sources.
Future<void> versions(Audit a) async {
  final t = a.t;
  final overrides = HttpOverrides.current;
  HttpOverrides.global = null;
  final pages = (await t.runAsync(Mirror.serve))!, late = Completer<void>();
  app.net.reset();
  final mirrors = [
    Mirror('m1', 'Manga of Tomorrow', Mirror.upTo(314), 1600, pages),
    Mirror('m2', 'Reader', Mirror.upTo(314), 900, pages),
    Mirror('m3', 'Very Long Scanlation Name', Mirror.upTo(314, skip: {7, 8, 9, 10, 11}), 1080, pages),
    Mirror('m4', 'Weekly', Mirror.upTo(298), 720, pages),
    Mirror('m5', 'Broken images', Mirror.upTo(250), 0, pages),
    Mirror('m6', 'Another reader', Mirror.upTo(120), 800, pages),
    Mirror('m7', 'Slow site', Mirror.upTo(9), 800, pages, gate: late),
    Mirror('m8', 'Lectura', Mirror.upTo(290), 900, pages, lang: 'es'),
    Mirror('m9', 'Manga en español', Mirror.upTo(140), 720, pages, lang: 'es'),
    Mirror('m10', 'Scans FR', Mirror.upTo(80), 720, pages, lang: 'fr'),
  ];
  for (final m in [OtherSite(), ...mirrors]) {
    app.sources[m.id] = m;
  }
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'series')))));
  await settle(t, 6);
  await a.check('All sources search');
  late.complete();
  await settle(t, 6);
  final found = find.byType(FoundTitles).evaluate().isNotEmpty, card = find.byType(BestCard).first;
  Future<void> open(IconData icon, String step) async {
    final at = find.descendant(of: card, matching: find.byIcon(icon));
    await t.ensureVisible(at.last);
    await settle(t);
    await t.tap(at.hitTestable().last);
    await settle(t, 6);
    await t.ensureVisible(card);
    await settle(t);
    await a.check(step);
  }

  final kept = <String, Source>{};
  if (found) {
    await t.tap(find.descendant(of: find.byType(FoundTitles), matching: find.byType(GalleryCard)).first);
    await settle(t, 6);
    await a.check('All sources search › title picked');
    await t.tap(find.text(tr('Use this')).hitTestable().first);
    await settle(t, 6);
    await a.check('All sources search › copy chosen');
    await t.tap(find.text('${languageName('es')}  2').hitTestable());
    await settle(t, 6);
    await a.check('All sources search › another language');
  } else {
    await t.tap(find.descendant(of: find.byType(BestVersions), matching: find.byType(TextButton)).hitTestable().first);
    await settle(t);
    await a.check('All sources search › order');
    await a.close();
    await open(Icons.expand_more, 'All sources search › other sources');
    await open(Icons.expand_more, 'All sources search › all sources');
  }
  await t.tap(find.text(tr('Catalogue')).hitTestable().last);
  await settle(t, 6);
  await a.check('Search, catalogue');
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  for (final id in [...app.sources.keys]) {
    kept[id] = app.sources[id]!;
    app.sources[id] = Empty(id);
  }
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'series')))));
  await settle(t, 6);
  await a.check('All sources search, nothing found');
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  app.sources.addAll(kept);
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => VersionsScreen(Site.series)));
  await settle(t, 6);
  await a.check('Compare sources');
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  final title = CatalogueTitle.fromMangaBaka(mbSeries(FakeTitle(9, Site.series.title,
      genres: const ['action', 'comedy', 'school_life'], tags: const ['Long Strip', 'Time Travel'], other: const {'ko': '두 줄이 필요한 긴 제목', 'es': 'Una serie larga'})))!;
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => CatalogueTitleScreen(title)));
  await settle(t, 6);
  await a.check('Catalogue title');
  await a.menusHere();
  for (final tab in ['Versions', 'Similar']) {
    await t.ensureVisible(find.textContaining(tr(tab)).first);
    await settle(t);
    await t.tap(find.textContaining(tr(tab)).hitTestable().first);
    await settle(t, 2);
    // Back to the top: a control scrolled under the pinned bar has no room to be tapped.
    await t.drag(find.byType(CustomScrollView).hitTestable().first, const Offset(0, 2000));
    await settle(t);
    await a.check('Catalogue title › $tab');
  }
  await t.drag(find.byType(CustomScrollView).hitTestable().first, const Offset(0, -600));
  await settle(t);
  await a.check('Catalogue title, scrolled', targets: false);
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => const CatalogueQueryScreen(CatalogueQuery(genres: {'action'}))));
  await settle(t, 6);
  await a.check('Catalogue by genre');
  if (find.byType(PickedBody).hitTestable().evaluate().isNotEmpty) {
    await t.tap(find.byType(CatalogueTile).hitTestable().first);
    await settle(t, 6);
    await a.check('Catalogue by genre › title picked');
  }
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  unawaited(editCatalogueTab(nav.keys['home']!.currentContext!, 0));
  await settle(t, 3);
  await a.check('Catalogue › filters');
  await a.close();
  app.sources.removeWhere((id, _) => id == 'other' || mirrors.any((m) => m.id == id));
  await t.runAsync(() => pages.close(force: true));
  HttpOverrides.global = overrides;
  app.net.reset();
}

/// Opens every section, then every settings page, then a series page.
Future<void> tour(Audit a) async {
  await tourSections(a);
  await tourSettings(a);
  await tourBackups(a);
  await tourPages(a);
}

Future<void> tourSections(Audit a) async {
  final t = a.t;
  for (final s in sections.keys) {
    nav.go(s);
    await settle(t);
    await a.check(sections[s]!.$1);
    await a.menusHere();
    if (s == 'history') {
      app.settings.private = true;
      await settle(t);
      await a.check('History, private');
      app.settings.private = false;
      await settle(t);
    }
    if (s == 'downloads') {
      final chapters = Site.series.chapters, was = nav.downloadsView.value;
      Gallery of(int n) => Site.series.chapterOf(chapters[n]);
      app.downloads.tasks.addAll([
        DlTask(of(0), DlStatus.running)..done = 7,
        DlTask(of(1)),
        DlTask(of(2), DlStatus.paused)..done = 3,
        DlTask(of(3), DlStatus.failed)..error = tr('The site took too long to answer. Try again in a few minutes.'),
        DlTask(of(4), DlStatus.done),
        DlTask(Gallery(source: Site.series.source, id: 'later', title: 'Waits too', pages: 12), DlStatus.queued, true),
        DlTask(Gallery(source: Site.series.source, id: 'whole', title: 'A whole series with a long name, asked for its chapters', kind: 'series'), DlStatus.running),
      ]);
      app.downloads.metered = true;
      nav.downloadsView.value = 'queue';
      await settle(t);
      await a.check('Downloads › queue');
      await a.menusHere();
      if (!a.touch) {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.tap(find.byType(GalleryCard).hitTestable().at(1));
        await t.tap(find.byType(GalleryCard).hitTestable().at(2));
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(t);
        await a.check('Downloads › queue, some selected');
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      app.downloads
        ..needs(Site.series.source, 'browserCheck')
        ..tasks.add(DlTask(Gallery(source: 'elsewhere', id: '1', title: 'Behind a sign-in', pages: 3)))
        ..needs('elsewhere', 'login');
      await settle(t);
      await a.check('Downloads › queue, sites that need you');
      app.downloads.setPaused(true);
      await settle(t);
      await a.check('Downloads › queue, paused');
      app.downloads.tasks.clear();
      app.downloads
        ..metered = false
        ..setPaused(false);
      nav.downloadsView.value = was;
      await settle(t);
      final saved = app.shelf.saved;
      saved.filter['library'] = 'yes';
      app.shelf.categoryChanged(saved);
      await settle(t);
      await a.check('Downloads › saved, filtered');
      saved.filter.clear();
      app.shelf.categoryChanged(saved);
      await settle(t);
    }
    if (s == 'feeds') {
      app.settings.tabs = [FeedTab('Newest', 'site', SearchQuery()), FeedTab('A feed with quite a long name', 'site', SearchQuery(text: 'series'))];
      await settle(t);
      await a.check('Feeds › with titles');
      await a.menusHere();
      app.settings.tabs = const [];
      await settle(t);
    }
    if (s == 'extensions') {
      final had = {...app.extensions.installed};
      for (var i = 0; i < 12; i++) {
        app.extensions.installed['many$i'] = Installed('many$i', '1.0.$i', '', {'name': i == 3 ? 'A site with quite a long name of its own' : 'Made-up site $i', 'site': 'https://many$i.example/', 'languages': ['en']});
      }
      t.element(find.byType(ExtensionsPage).hitTestable()).markNeedsBuild();
      nav.go('library');
      await settle(t);
      nav.go('extensions');
      await settle(t);
      await a.check('Extensions › many');
      app.extensions.installed
        ..clear()
        ..addAll(had);
    }
    if (s == 'blacklist') {
      app.settings.rules = [
        BlRule(pattern: 'spoilers', action: BlAction.blur),
        BlRule(pattern: 'comedy', action: BlAction.dim, sources: {'site'}),
        BlRule(field: BlField.title, match: BlMatch.contains, pattern: 'a rather long piece of a title that goes on'),
        BlRule(field: BlField.pages, pattern: '<5', enabled: false),
        BlRule(field: BlField.character, match: BlMatch.wildcard, pattern: 'some*', action: BlAction.allow, list: 'Imported'),
        BlRule(match: BlMatch.regex, pattern: '(', list: 'Imported'),
      ];
      await settle(t);
      await a.check('Filters › with rules');
      await a.menusHere();
      if (!a.touch && find.byType(RulePanel).evaluate().isNotEmpty) {
        await t.tap(find.text('comedy').hitTestable());
        await settle(t);
        await a.check('Filters › another rule');
        await t.tap(find.text(tr('New rule')).hitTestable().first);
        await settle(t);
        await a.check('Filters › new rule');
        await t.tap(find.text(tr('Cancel')).hitTestable());
        await settle(t);
      }
      app.settings.rules = const [];
      await settle(t);
    }
    if (s == 'favorites') {
      app.sources['other'] = OtherSite();
      t.element(find.byType(FavoritesScreen)).markNeedsBuild();
      await settle(t);
      await a.check('Favorites › two sites');
      app.sources.remove('other');
      t.element(find.byType(FavoritesScreen)).markNeedsBuild();
      await settle(t);
    }
    if (s == 'updates') {
      final series = app.shelf[Site.series.seriesKey]!.gallery, chapters = await app.shelf.chaptersOf(series.seriesKey);
      app.shelf.refresh(Gallery(source: series.source, id: series.id, title: series.title, kind: 'series', chapters: [
        ...chapters,
        for (var n = 901; n <= 903; n++) Chapter(id: 'new$n', title: 'The one with a long name of its own', number: n.toDouble(), pages: 12),
      ]));
      app.history.markRead([series.chapterOf(Chapter(id: 'new902', title: '', number: 902, pages: 12))]);
      await settle(t);
      await a.check('Updates, with new chapters');
      await a.menusHere();
      await t.tap(find.byTooltip(tr('Show each chapter')).hitTestable().first);
      await settle(t);
      await a.check('Updates, each chapter of a row');
      await t.tap(find.byTooltip(tr('Hide each chapter')).hitTestable().first);
      await settle(t);
      await unchecked(a);
    }
    if (s == 'search' && !a.touch) {
      final filters = find.byTooltip(tr('Filters')).hitTestable();
      if (filters.evaluate().isNotEmpty) {
        await t.tap(filters.first);
        await settle(t);
        await a.check('Search › filters');
        app.settings.set('search.panel', false);
        await a.close();
      }
    }
    // Bars change as a page scrolls (compact buttons, folded titles).
    final lists = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).hitTestable();
    if (lists.evaluate().isNotEmpty) {
      await t.drag(lists.first, const Offset(0, -500));
      await settle(t);
      await a.check('${sections[s]!.$1}, scrolled', targets: false);
      await t.drag(lists.first, const Offset(0, 2000));
      await settle(t);
    }
  }
}

/// What Settings › Backup and reset can go back to.
Future<void> _earlier(Audit a) => a.t.runAsync(() async {
      await app.earlierSettings.import(app.settings.snapshot());
      await app.shelf.import(await app.shelf.exportJson());
    });

/// The settings pages, and an import from Mihon.
Future<void> tourSettings(Audit a) async {
  final t = a.t;
  nav.go('settings');
  await _earlier(a);
  for (final cat in settingsPages.where((p) => p.ui != (a.touch ? 'desktop' : 'touch')).map((p) => p.name)) {
    nav.settingsCategory.value = cat;
    await settle(t);
    await a.check('Settings › $cat');
    await a.menusHere();
    final more = find.text(tr('More options'));
    if (more.evaluate().isNotEmpty) {
      await t.ensureVisible(more);
      await settle(t);
      await t.tap(more);
      await settle(t);
      await a.check('Settings › $cat › More options', targets: false);
      await a.menusHere();
    }
  }
  nav.settingsCategory.value = null;
  await importMihon(a);
}

/// Full backups, automatic ones and linked devices.
Future<void> tourBackups(Audit a) async {
  nav.go('settings');
  await _earlier(a);
  await fullBackup(a);
  await syncDevices(a);
}

/// The first start, a title's pages, the reader and what opens over them.
Future<void> tourPages(Audit a) async {
  final t = a.t;
  t.binding.defaultBinaryMessenger.setMockStreamHandler(const EventChannel('hon/battery'), MockStreamHandler.inline(onListen: (_, s) => s.success([82, false])));
  nav.go('library');
  await settle(t);
  final before = app.settings.s('ui.language');
  final seen = app.settings.raw('about.seen');
  app.persist = true;
  app.settings
    ..languageAsked = false
    ..adultAsked = false
    ..set('about.seen', null);
  app.folder.storage == null ? null : app.settings.folderAsked = false;
  final root = t.state<NavigatorState>(find.byType(Navigator).first);
  root.push(MaterialPageRoute<void>(builder: (_) => const FirstStart()));
  await settle(t, 6);
  app.persist = false;
  await a.check('First start › language');
  await t.tap(find.text(tr('Continue')));
  await settle(t, 6);
  await a.check('First start › adult content, not answered');
  await t.tap(find.text(tr('Hide')).last);
  await settle(t);
  await a.check('First start › adult content');
  if (app.folder.storage != null) {
    await t.tap(find.text(tr('Continue')));
    await settle(t, 6);
    await a.check('First start › library folder');
  }
  root.pop();
  await settle(t, 6);
  root.push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: SafeArea(child: EmptyLibrary(tr('Nothing here yet'))))));
  await settle(t, 6);
  await a.check('Library, empty');
  root.pop();
  await settle(t, 6);
  app.settings
    ..set('bl.adult', null)
    ..set('about.seen', seen);
  if (app.folder.storage != null) {
    app.settings.set('dl.dir', '/storage/1A2B-3C4D/Manga');
    unawaited(askLibraryFolder(nav.keys['library']!.currentContext!, lost: true));
    await settle(t, 6);
    await a.check('The library folder is gone');
    root.pop();
    app.settings.set('dl.dir', null);
    await settle(t, 6);
  }
  app.settings.set('ui.language', before);
  await settle(t);
  // Read, started and unread chapters.
  app.history
    ..markRead([for (final c in Site.series.chapters.take(9)) Site.series.chapterOf(c)])
    ..record(Site.series.chapterOf(Site.series.chapters[9]), 4);
  nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(Site.bare)));
  await settle(t, 6);
  expect(find.text(tr('No chapters yet'), skipOffstage: false), findsOneWidget);
  await a.check('Series page › no chapters');
  nav.keys['library']!.currentState!.pop();
  await settle(t);
  await doubted(a);
  app.history.record(Site.long.chapterOf(Site.long.chapters[611]), 4);
  nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(Site.long)));
  await settle(t, 6);
  Finder handle() => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == tr('Go to a chapter'));
  await Scrollable.ensureVisible(t.element(find.byType(BrowseRows, skipOffstage: false).last));
  await settle(t, 2);
  await a.check('Series page › chapters');
  final touch = !isDesktop(t.element(handle().last));
  if (touch) {
    await t.drag(find.byType(DetailScreen).last, const Offset(0, -60));
    await settle(t, 2);
    await t.tapAt(t.getRect(handle().last).centerRight - const Offset(10, 0));
    await settle(t, 2);
    await a.check('Series page › go to a chapter');
    await t.enterText(find.byType(TextField).last, '700');
    await t.tap(find.text(tr('Go')).last);
    await settle(t, 2);
  }
  int at() => int.parse(t.widget<Semantics>(handle().last).properties.value!);
  final g = await t.startGesture(t.getCenter(handle().last), kind: touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse);
  await g.moveBy(const Offset(0, 5));
  final from = at();
  await g.moveBy(const Offset(0, 120));
  await settle(t, 2);
  await a.check('Series page › browsing chapters');
  await g.moveBy(Offset(0, 120 * (at() - 614) / (from - at())));
  await g.up();
  await settle(t, 2);
  expect(find.textContaining('612').hitTestable(), findsWidgets);
  await a.check('Series page › deep in the chapters');
  nav.keys['library']!.currentState!.pop();
  await settle(t);
  app.history.markUnread([Site.long.chapterOf(Site.long.chapters[611])]);
  nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(Site.series)));
  await settle(t, 6);
  await a.check('Series page');
  Finder inLibrary() => [find.text(tr('In library')), find.byTooltip(tr('In library'))].map((f) => f.hitTestable()).firstWhere((f) => f.evaluate().isNotEmpty, orElse: () => find.byKey(const ValueKey('none')));
  if (inLibrary().evaluate().isEmpty) {
    // Where there's no room for it beside the main button.
    await t.tap(find.descendant(of: find.byType(TitleButtons), matching: find.byTooltip(tr('More'))).hitTestable().first);
    await settle(t, 4);
  }
  await t.tap(inLibrary().first);
  await settle(t, 4);
  expect(find.text(tr('Automatic downloads')), findsOneWidget);
  await a.check('Series page › library menu');
  await a.close();
  if (!a.touch) {
    await t.tap(find.text(tr('Select all')).hitTestable().first);
    await settle(t, 2);
    await a.check('Series page › every chapter selected');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 2);
  }
  app.settings.setChapterFilter(Site.series.key, app.settings.chapterFilterFor(Site.series.key).copyWith(saved: 'saved'));
  await settle(t, 2);
  expect(find.text(tr('No chapters match the filter'), skipOffstage: false), findsWidgets);
  await a.check('Series page › no chapter matches the filter');
  app.settings.setChapterFilter(Site.series.key, app.settings.chapterFilterFor(Site.series.key).copyWith(saved: 'all'));
  await settle(t, 2);
  app.downloads.file!.show(error: tr('the disk is full'));
  await settle(t, 2);
  expect(find.textContaining(tr('the disk is full')), findsOneWidget);
  await a.check('Series page › a notice over it');
  app.downloads.file!.show();
  await settle(t, 2);
  await a.menusHere();
  // A wide window has it under the title, with no tab.
  if (find.text(tr('About')).evaluate().isNotEmpty) {
    await t.ensureVisible(find.text(tr('About')).first);
    await settle(t);
    await t.tap(find.text(tr('About')).hitTestable().first);
    await settle(t, 2);
    await t.drag(find.byType(CustomScrollView).hitTestable().first, const Offset(0, 2000));
    await settle(t);
    await a.check('Series page › About');
  }
  await t.drag(find.byType(CustomScrollView).hitTestable().first, const Offset(0, -600));
  await settle(t);
  await a.check('Series page, scrolled', targets: false);
  nav.keys['library']!.currentState!.pop();
  await settle(t);

  await t.drag(find.byType(GalleryGrid).hitTestable().first, const Offset(0, -500));
  await settle(t);
  await a.check('Library, scrolled', targets: false);
  app.downloads.file!.show(error: tr('the disk is full'));
  await settle(t, 2);
  expect(find.textContaining(tr('the disk is full')), findsOneWidget);
  await a.check('Library › a notice over it', targets: false);
  app.downloads.file!.show();
  await settle(t, 2);
  await t.drag(find.byType(GalleryGrid).hitTestable().first, const Offset(0, 2000));
  await settle(t);
  app.settings.set('lib.reading', 'line');
  await settle(t);
  await a.check('Library, one line');
  if (find.byTooltip(tr('Show as a list')).evaluate().isNotEmpty) {
    await t.tap(find.byTooltip(tr('Show as a list')));
    await settle(t);
    await a.check('Library as a list');
    await t.tap(find.byTooltip(tr('Show as covers')));
    await settle(t);
  }

  // A card's own menu: long press on touch, right click on desktop.
  final card = find.byType(GalleryCard).hitTestable().first;
  List<MenuAct>? items;
  debugMenuShown = (x) => items = x;
  if (a.touch) {
    await t.longPress(card);
  } else {
    await t.tap(card, buttons: kSecondaryButton);
  }
  await settle(t, 2);
  debugMenuShown = null;
  a.page = 'Library › card menu';
  if (items == null) {
    a.add('a card has no menu');
  } else {
    a.menus[a.page] = items!;
    menuProblems(items!).forEach(a.add);
    await a.shot(a.page);
    a._texts();
  }
  await a.close();
  app.settings.set('lib.reading', null);
  await settle(t);

  await t.tap(find.byTooltip(tr('Filter, sort and display')).hitTestable().first);
  await settle(t, 3);
  await a.check('Library › filter, sort and display');
  await t.ensureVisible(find.text(tr('Display')).first);
  await t.tap(find.text(tr('Display')).first);
  await settle(t, 2);
  await a.check('Library › filter, sort and display › Display');
  await a.close();

  // The user's own files, found but not imported yet: a series, titles and what can't be read.
  late Directory own;
  await t.runAsync(() async {
    own = await Directory('${(await Directory.systemTemp.createTemp('hon-audit-own')).path}/Manga').create();
    cbz('${own.path}/A long series title that needs two lines/Chapter 1.cbz');
    cbz('${own.path}/A long series title that needs two lines/Chapter 2.cbz');
    cbz('${own.path}/Akira.cbz');
    cbz('${own.path}/Domu.cbz');
    File('${own.path}/Old scan.cbr').writeAsStringSync('Rar!');
  });
  testPick = (_) async => (paths: [own.path], skipped: const <String>[]);
  unawaited(importLocal(nav.keys['library']!.currentContext!, folder: true));
  await settle(t, 6);
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
  await settle(t, 6);
  expect(find.text('Akira'), findsOneWidget);
  await a.check('Library › import');
  await a.menusHere();

  // The same folder, read where it is.
  await t.tap(find.text(tr('Copy to the library')));
  await settle(t, 4);
  await t.tap(find.text(tr('Leave where they are')));
  await settle(t, 4);
  for (var i = 0; i < 40 && find.text('Akira').evaluate().isEmpty; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(milliseconds: 100));
  }
  await settle(t, 4);
  await a.check('Library › import, left in place');
  await a.menusHere();
  testPick = null;

  // In the library, with its drive taken out.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
  }

  await t.tap(find.text(plural(3, 'Add 1 title', 'Add {n} titles')));
  await until(() => app.linked.folders.isNotEmpty && !app.linked.checking(app.linked.folders.single));
  final folder = app.linked.folders.single;
  own.renameSync('${own.path}-away');
  unawaited(app.linked.look());
  await until(() => folder.there == false);
  await t.pump(const Duration(seconds: 5));
  await settle(t, 6);
  await a.check('Library › a drive not connected');
  final series = app.shelf.entries.values.firstWhere((e) => e.gallery.isSeries && app.linked.knows(e.key)).gallery;
  // The contrast check takes a flat cover for the text's background.
  app.settings.set('detail.cover', 'none');
  openDetail(nav.keys['library']!.currentContext!, series);
  await until(() => app.library.byKey[series.key]!.chapters.length == 2);
  await settle(t, 4);
  await a.check('Title › its drive not connected');
  nav.keys['library']!.currentState!.pop();
  app.settings.set('detail.cover', null);
  await settle(t);
  openSettings('Downloads');
  await settle(t, 4);
  await a.check('Settings › Downloads › a folder not connected');
  await a.menusHere();
  unawaited(app.linked.forget(folder));
  await until(() => app.linked.folders.isEmpty && !app.shelf.entries.keys.any(app.linked.knows));
  own.parent.deleteSync(recursive: true);
  nav.settingsCategory.value = null;
  nav.go('library');
  await settle(t);

  await moveLibrary(a);

  // The library's own folder, its drive taken out.
  final lib = app.library, was = (lib.items, {...lib.byKey}), home = Directory(app.root), hadHome = home.existsSync();
  final kept = lib.items.any((i) => i.path.startsWith(app.root)) ? lib.items : [LibraryItem(Site.single(0), '${app.root}/0', DateTime(2026))];
  lib
    ..items = kept
    ..byKey = {for (final i in kept) i.gallery.key: i};
  if (hadHome) home.renameSync('${home.path}-away');
  unawaited(lib.look());
  await until(() => lib.away != null);
  nav.go('library');
  await settle(t, 4);
  await a.check('Library › its folder not connected');
  nav.go('downloads');
  await settle(t, 4);
  await a.check('Downloads › the library not connected');
  lib
    ..items = []
    ..byKey = {};
  await t.runAsync(lib.look);
  if (hadHome) Directory('${home.path}-away').renameSync(home.path);
  lib
    ..items = was.$1
    ..byKey = was.$2;
  await settle(t);

  nav.go('home');
  await settle(t);
  openSource(nav.keys['home']!.currentContext!, app.sources['site']!);
  await settle(t, 6);
  await a.check('Source page');
  await a.menusHere();
  nav.keys['home']!.currentState!.pop();
  await settle(t);

  await versions(a);
  await settle(t);

  // A theme from a repo, a site of the user's own on it, and adding another.
  if (!app.extensions.installed.containsKey('com.mine')) {
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp('hon-theme');
      File('${d.path}/wp.js').writeAsStringSync(auditTheme);
      File('${d.path}/index.json').writeAsStringSync('{"name":"Themes","themes":[{"id":"wp","name":"Madara","version":"1.0.0","url":"wp.js"}],"extensions":[]}');
      final repo = await app.extensions.preview(d.uri.toString());
      app.extensions.addRepo(repo);
      await app.extensions.installTheme(repo.themes.single, repo);
      await app.extensions.addSite('wp', {'id': 'com.mine', 'name': 'Mine', 'site': 'https://mine.com', 'languages': ['en']});
      await d.delete(recursive: true);
    });
  }
  nav.go('home');
  await settle(t);
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => const AddSiteScreen()));
  for (var i = 0; i < 20 && find.byType(TextField).evaluate().isEmpty; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
  }
  await settle(t, 2);
  await a.check('Extensions › add a site');
  nav.keys['home']!.currentState!.pop();
  await settle(t);
  nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ExtensionPage('com.mine')));
  await settle(t, 2);
  await a.check('Extensions › a site on a theme');
  // With a version before to go back to, its own and its theme's.
  final mine = app.extensions.installed['com.mine']!, wp = app.extensions.themes['wp']!;
  mine.previous = PreviousVersion('0.9.0', '', mine.manifest);
  wp.previous = PreviousVersion('0.9.0', '', wp.manifest);
  app.extensions.setAppend('com.mine', '');
  await settle(t);
  for (var i = 0; i < 3; i++) {
    final lists = t.stateList<ScrollableState>(find.descendant(of: find.byType(ExtensionPage), matching: find.byType(Scrollable)));
    final page = lists.reduce((a, b) => b.position.viewportDimension > a.position.viewportDimension && b.position.axis == Axis.vertical ? b : a).position;
    page.jumpTo(page.maxScrollExtent);
    await t.pump();
  }
  expect(find.text(tr('Go back')), findsNWidgets(2));
  await settle(t);
  await a.check('Extensions › going back');
  nav.keys['home']!.currentState!.pop();
  await settle(t);

  // The questions before an update reaches further, and before another copy replaces one.
  final extContext = nav.keys['home']!.currentContext!;
  unawaited(confirmUpdate(extContext, NeedsOk('com.mine', 'Mine', ['collect.example.com', 'images.collect.example.com'], ['session'])));
  await settle(t, 2);
  await a.check('Extensions › an update that reaches further');
  await a.close();
  unawaited(confirmUpdate(extContext, NeedsOk('com.mine', 'Mine', [], [], major: '2.0.0')));
  await settle(t, 2);
  await a.check('Extensions › a big update');
  await a.close();
  unawaited(confirmReplace(extContext, 'Mine'));
  await settle(t, 2);
  await a.check('Extensions › replace from elsewhere');
  await a.close();
  unawaited(confirm(extContext, tr('Clear history?'), tr('Reading positions and chapters marked read go too.'), ok: tr('Clear'), danger: true));
  await settle(t, 2);
  await a.check('A confirmation that deletes');
  await a.close();

  // Hon's own files: one that can't be saved, one opened from its copy, one that can't be read.
  app.downloads.file!.show(error: tr('the disk is full'));
  app.history.db.show(recovered: (copyFrom: DateTime.now().subtract(const Duration(hours: 2)), keptAs: 'history.json.damaged'));
  app.settings.store!.show(unreadable: tr("Hon isn't allowed to read it"));
  app.secrets.problem = tr('no keyring is running');
  await settle(t, 2);
  await a.check('Files that could not be saved or read');
  for (final (_, f) in app.stores) {
    f.show();
  }
  app.secrets.dismissProblem();
  await settle(t);

  nav.go('library');
  await settle(t);
  // Over everything, as openReader does.
  root.push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(Site.single(1), pages: pages)));
  await settle(t, 6);
  await a.check('Reader');
  app.settings
    ..set('reader.pageNumber', true)
    ..set('reader.clock', true);
  await settle(t);
  await a.check('Reader › page number, time and battery');
  app.settings.private = true;
  await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
  await settle(t, 4);
  await a.check('Reader › private');
  await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
  app.settings.private = false;
  await settle(t, 4);
  app.settings
    ..set('reader.pageNumber', null)
    ..set('reader.clock', null);
  await settle(t);
  await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
  await settle(t, 4);
  await a.check('Reader › controls');
  await t.tap(find.byTooltip(tr('Reader settings')).hitTestable().first);
  await settle(t, 6);
  await a.check('Reader › settings');
  if (find.byType(ChoiceField<String>).hitTestable() case final field when field.evaluate().isNotEmpty) {
    await t.tap(field.first);
    await settle(t, 2);
    await a.check('Reader › settings › choices of a field');
    await a.close();
  }
  isDesktop(t.element(find.byType(ReaderScreen))) ? await t.tap(find.byTooltip(tr('Close'))) : root.pop();
  await settle(t);
  // Named by its label on Android, by its tooltip as an icon.
  await t.tap([find.text(tr('Look')), find.byTooltip(tr('Page look'))].map((f) => f.hitTestable()).firstWhere((f) => f.evaluate().isNotEmpty).first);
  await settle(t, 6);
  await a.check('Reader › page look');
  isDesktop(t.element(find.byType(ReaderScreen))) ? await t.tap(find.byTooltip(tr('Close'))) : root.pop();
  await settle(t);
  await a.menusHere();
  root.pop();
  await settle(t);

  if (isDesktop(t.element(find.byType(Navigator).first)) && t.view.physicalSize.width / t.view.devicePixelRatio >= 800) {
    app.settings.set('reader.chaptersOpen', true);
    root.push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(Site.series.chapterOf(Site.series.chapters[4]), pages: pages, chapters: (_, _) async => null)));
    await settle(t, 6);
    await t.tapAt(t.getCenter(find.byType(PageView)));
    await settle(t, 4);
    await a.check('Reader › chapters beside the page');
    root.pop();
    await settle(t);
    app.settings.set('reader.chaptersOpen', false);
  }

  root.push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(Site.series.chapterOf(Site.series.chapters[4]), pages: pages, chapters: (_, _) async => null)));
  await settle(t, 6);
  await t.tapAt(t.getCenter(find.byType(PageView)));
  await settle(t, 4);
  await a.check('Reader › controls of a chapter');
  await t.tap(find.byTooltip(tr('Chapters')).hitTestable());
  await settle(t, 6);
  await a.check('Reader › chapters over the page');
  ReaderChapters.fits(t.element(find.byType(ReaderScreen))) ? await t.tapAt(t.getCenter(find.byType(PageView))) : root.pop();
  await settle(t);
  root.pop();
  await settle(t);

  root.push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(Site.series.chapterOf(Site.series.chapters[4]), pages: pages)));
  await settle(t, 6);
  await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
  await settle(t, 6);
  expect(find.text(tr('Save page…')), findsOneWidget);
  await a.check('Reader › page menu');
  root.pop();
  await settle(t);
  app.settings.set('reader.double', 'always');
  await settle(t, 4);
  await t.tapAt(t.getCenter(find.byType(PageView)));
  await settle(t, 4);
  // Named by its value on Android, by its tooltip as an icon.
  final tool = [find.text(tr('Two pages')), find.byTooltip(tr('Pages'))].map((f) => f.hitTestable());
  await t.tap(tool.firstWhere((f) => f.evaluate().isNotEmpty).first);
  await settle(t, 4);
  expect(find.text(tr('Shift pages by one')), findsOneWidget);
  await a.check('Reader › pages menu, two on');
  root.pop();
  await settle(t);
  app.settings.set('reader.double', null);
  await settle(t);
  root.pop();
  await settle(t);

  // Past a chapter's last page, where reading waits at the gap: what ended and what comes next.
  app.settings.set('reader.runOn', false);
  final chapter = Site.series.chapterOf(Site.series.chapters[1]);
  root.push(MaterialPageRoute<void>(
      builder: (_) => ReaderScreen(chapter, pages: pages, start: pages.length - 1, chapters: (g, d) async {
            final c = Site.series.chapters[d > 0 ? 2 : 0];
            return Neighbour(label: c.label, load: () async => (gallery: Site.series.chapterOf(c), pages: pages));
          })));
  await settle(t, 6);
  await t.drag(find.byType(PageView), Offset(-t.getSize(find.byType(PageView)).width * .8, 0));
  await settle(t, 6);
  expect(find.textContaining(Site.series.chapters[2].label), findsOneWidget);
  await a.check('Reader › end of a chapter');
  root.pop();
  await settle(t);
  app.settings.set('reader.runOn', true);

  // From a chapter's last page into the next one, turning pages and scrolling.
  for (final mode in ['ltr', 'webtoon']) {
    app.settings.pickMode(chapter, mode, tall: false);
    root.push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(chapter, pages: pages, start: pages.length - 1, chapters: (g, d) async {
              if (d < 0 || g.key != chapter.key) return null;
              final c = Site.series.chapters[2];
              return Neighbour(label: c.label, missing: const [(3, 3), (5, 12)], load: () async => (gallery: Site.series.chapterOf(c), pages: pages));
            })));
    await settle(t, 6);
    if (mode == 'ltr') {
      await t.drag(find.byType(PageView), Offset(-t.view.physicalSize.width / t.view.devicePixelRatio * .8, 0));
    } else {
      final strip = t.widget<ListView>(find.descendant(of: find.byType(ReaderScreen), matching: find.byType(ListView))).controller!;
      for (var i = 0; i < 20 && find.text(tr('Finished: {chapter}', {'chapter': chapter.chapterTitle})).hitTestable().evaluate().isEmpty; i++) {
        strip.jumpTo(strip.offset + 200);
        await t.pump();
      }
    }
    await settle(t, 6);
    expect(find.text(Site.series.chapters[2].label), findsWidgets, reason: mode);
    await a.check('Reader › into the next chapter ($mode)');
    root.pop();
    await settle(t);
  }

  // Past the last chapter, and back from a jump to its end.
  app.settings.pickMode(chapter, 'ltr', tall: false);
  for (final (name, ending) in [
    ('up to date', Ending(upToDate: true, posted: DateTime.now().subtract(const Duration(days: 3)))),
    ('later chapters hidden', const Ending(hidden: 12)),
    ("the site didn't answer", const Ending(silent: 'A Site With a Long Name')),
  ]) {
    root.push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(chapter, pages: pages, start: pages.length - 1, chapters: (_, _) async => null, ending: (_, _) async => ending)));
    await settle(t, 6);
    await t.drag(find.byType(PageView), Offset(-t.view.physicalSize.width / t.view.devicePixelRatio * .8, 0));
    await settle(t, 6);
    expect(find.text(tr('No next chapter')), findsNothing);
    await a.check('Reader › after the last chapter ($name)');
    root.pop();
    await settle(t);
  }
  root.push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(chapter, pages: pages)));
  await settle(t, 6);
  await t.sendKeyEvent(LogicalKeyboardKey.end);
  await settle(t, 4);
  if (find.byType(Slider).evaluate().isEmpty) await t.tapAt(t.getCenter(find.byType(PageView)));
  await settle(t, 6);
  expect(find.byTooltip(tr('Back to page {page}', {'page': 1})), findsOneWidget);
  await a.check('Reader › back after a jump');
  root.pop();
  await settle(t);

  // Opened before its chapter came: a spinner, or what went wrong.
  unawaited(root.push(MaterialPageRoute<void>(builder: (_) => ReaderLoading(title: Site.series.title, load: () => Completer<Widget>().future))));
  await settle(t);
  await a.check('Reader › loading');
  root.pop();
  await settle(t);
  unawaited(root.push(MaterialPageRoute<void>(
      builder: (_) => ReaderLoading(title: Site.series.title, load: () async => throw ReaderProblem(tr('No chapter to read'))))));
  await settle(t);
  await a.check('Reader › could not open');
  root.pop();
  await settle(t);

  // Last: this tour's titles have no files, as if their drive was out, and then nothing is moved.
  if (app.folder.storage case final FakeStorage phone?) {
    app.library
      ..items = []
      ..byKey = {};
    final hold = phone.holdDates = Completer<void>();
    File('${phone.dir.path}/old/One/001.png')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(File('${phone.dir.path}/p0.png').readAsBytesSync());
    app.settings.libraryRest = ['${phone.dir.path}/old'];
    nav.go('settings');
    nav.settingsCategory.value = 'Downloads';
    await settle(t);
    await a.check('Settings › Downloads › a move to go on with');
    unawaited(bringTitles(nav.keys['settings']!.currentContext!));
    await settle(t);
    await a.check('Moving the library');
    hold.complete();
    for (var i = 0; i < 100 && find.byType(AlertDialog).evaluate().isNotEmpty; i++) {
      await settle(t);
    }
    expect(app.folder.rest, isEmpty);
  }
}

const auditTheme = '''
var theme = {
  manifest: { id: 'wp', name: 'Madara', version: '1.0.0', fields: [
    { key: 'path', type: 'text', label: 'Series folder', default: 'manga' },
    { key: 'paged', type: 'toggle', label: 'Chapters in pages' },
  ] },
  extension(c) {
    return { manifest: { id: c.id, name: c.name, version: c.version, api: 1, site: c.site + '/', languages: c.languages, hosts: [c.site.replace('https://', '')] },
      async search() { return { items: [] }; }, async item(id) { return { id: id, title: id }; }, async page() { return ''; } };
  },
};
''';

/// Pages for the reader: plain coloured pictures with a number.
late List<LocalPage> pages;

Future<void> drawPages(Directory d) async {
  pages = [];
  for (var i = 0; i < 4; i++) {
    final r = ui.PictureRecorder();
    final c = Canvas(r)..drawColor(Color.lerp(const Color(0xFFEDE6DA), const Color(0xFFC9D6E3), i / 3)!, BlendMode.src);
    c.drawRect(const Rect.fromLTWH(60, 80, 600, 900), Paint()..color = const Color(0xFF333333).withValues(alpha: .15));
    final img = await r.endRecording().toImage(720, 1080);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    final f = File('${d.path}/p$i.png')..writeAsBytesSync(png!.buffer.asUint8List());
    pages.add(FilePage(f));
  }
}

void main() {
  test('wording rules catch what they should', () {
    expect(wordingProblems('Open in browser'), isEmpty);
    expect(wordingProblems('Open In Browser'), isNotEmpty);
    expect(wordingProblems('Sign in to E-Hentai'), isEmpty);
    expect(wordingProblems('Export...'), isNotEmpty);
    expect(wordingProblems(' Delete'), isNotEmpty);
    expect(menuProblems([const MenuAct('Delete', null), const MenuAct('Delete', null)]), isNotEmpty);
    expect(menuProblems([MenuAct('Delete files', () {})]), contains(contains('red')));
  });

  test('every layout has its file', () {
    expect({for (final c in configs) 'test/ui_audit/${c.name.replaceAll('-', '_').toLowerCase()}_test.dart'},
        {for (final f in Directory('test/ui_audit').listSync()) f.path.replaceAll(r'\', '/')});
  });
}

/// The whole tour in the layout named [config].
void audit(String config) {
  final c = configs.firstWhere((c) => c.name == config);
  testWidgets('UI audit: ${c.name}', (t) async {
    final a = await boot(t, c);
    await tour(a);
    if (only != null) expect(a.checked, isNot(0), reason: 'no page is named “${only!.pattern}”');
    final free = {for (final s in sections.values) s.$2};
    a.problems.addAll([for (final p in iconProblems(a.menus, free: free)) '[${c.name}] $p']);
    if (a.problems.isNotEmpty) {
      // ignore: avoid_print
      print(a.problems.join('\n'));
    }
    expect(a.problems, isEmpty, reason: '${a.problems.length} UI problems in ${c.name}');
    await t.pumpWidget(const SizedBox());
    await settle(t, 1);
  }, timeout: const Timeout(Duration(minutes: 6)));
}
