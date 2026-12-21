// A series page in the iOS style: Read as the accent capsule and the other buttons in one glass
// capsule floating over the chapters (frosted, since the list runs under it). Android keeps its
// boxes. Scrolling tabs get Apple's capsule.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'touch_test.dart' show ChapterSource;
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

class _Series extends ChapterSource {
  static final series = Gallery(source: 'ch', id: 's', title: 'Moon River', kind: 'series', chapters: [
    for (var i = 1; i <= 30; i++) Chapter(id: 'c$i', title: 'Episode $i', number: i.toDouble(), pages: 4, posted: i == 30 ? DateTime.now().subtract(const Duration(days: 3)) : null),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

Future<void> open(WidgetTester t, String style) async {
  await start(t, layout: 'touch', size: const Size(390, 844), style: style);
  app.sources['ch'] = _Series();
  app.shelf.add(_Series.series);
  await t.pumpWidget(const ReaderApp());
  await t.pumpAndSettle();
  nav.keys[nav.current]!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(_Series.series)));
  await t.pumpAndSettle();
}

Finder readButton() => find.ancestor(of: find.byType(ReadLabel), matching: find.byWidgetPredicate((w) => w is FilledButton));

ShapeBorder? shapeOf(WidgetTester t, Finder button) => t.widget<Material>(find.descendant(of: button, matching: find.byType(Material)).first).shape;

void main() {
  testWidgets('iOS: Read is a capsule, the other buttons share a frosted glass capsule', (t) async {
    await open(t, 'ios');
    expect(shapeOf(t, readButton()), isA<StadiumBorder>());
    final group = find.ancestor(of: find.byTooltip('In library'), matching: find.byType(GlassGroup));
    expect(group, findsOneWidget);
    expect(t.getSize(group).height, Glass.toolbar);
    expect(t.widget<GlassGroup>(group).blur, isTrue, reason: 'the chapters scroll under it');
    expect(t.getCenter(group).dy, closeTo(t.getCenter(readButton()).dy, .5));
    expect(find.descendant(of: group, matching: find.byType(BackdropFilter)), findsOneWidget);
  });

  testWidgets('iOS: its glass and the tab bar’s blur in one pass', (t) async {
    await open(t, 'ios');
    final filters = find.byType(BackdropFilter);
    expect(filters, findsNWidgets(4), reason: 'tab bar, search circle, button capsule, the page\'s tabs');
    final groups = {
      for (final e in filters.evaluate()) e.findAncestorWidgetOfExactType<BackdropGroup>(),
    };
    expect(groups.length, 1);
  });

  testWidgets('a series shows how many chapters it has, how many are read and when it last updated, centred', (t) async {
    await open(t, 'material');
    expect(find.text('30 chapters', findRichText: true), findsOneWidget);
    expect(find.textContaining('3 days ago', findRichText: true), findsOneWidget);
    expect(find.textContaining('read', findRichText: true), findsNothing, reason: 'nothing read yet');
    final chapters = t.getRect(find.text('30 chapters', findRichText: true));
    final updated = t.getRect(find.textContaining('3 days ago', findRichText: true));
    expect((chapters.left + updated.right) / 2, closeTo(390 / 2, 12), reason: 'two figures sit in the middle');

    app.history.markRead([for (final c in _Series.series.chapters.take(2)) _Series.series.chapterOf(c)]);
    await t.pumpAndSettle();
    expect(find.text('2 read', findRichText: true), findsOneWidget);
  });

  testWidgets('Android keeps its rounded Read and boxed buttons', (t) async {
    await open(t, 'material');
    expect(shapeOf(t, readButton()), isA<RoundedRectangleBorder>());
    expect(find.byType(GlassGroup), findsNothing);
  });

  test('scrolling tabs: Apple’s capsule in the iOS style, Material’s underline otherwise', () {
    expect(buildTheme(Brightness.dark, desktop: false, ios: true).tabBarTheme.indicator, isA<CapsuleIndicator>());
    expect(buildTheme(Brightness.dark, desktop: false, ios: true).tabBarTheme.dividerColor, Colors.transparent);
    expect(buildTheme(Brightness.dark, desktop: false).tabBarTheme.indicator, isNull);
  });
}
