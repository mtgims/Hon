// The iOS style's own controls: Apple's segmented capsule, capsule buttons, glass button groups.
// Material's stay as they were.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

Future<void> host(WidgetTester t, String style, Widget child) async {
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('ui.style', style);
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(platform: style == 'ios' ? TargetPlatform.iOS : TargetPlatform.android),
    home: Scaffold(body: Center(child: child)),
  ));
}

Widget segments(ValueNotifier<String> v) => SizedBox(
      width: 300,
      child: ValueListenableBuilder(
        valueListenable: v,
        builder: (_, x, _) => AppSegments(segments: const [('a', 'Queue'), ('b', 'Saved'), ('c', 'Failed')], selected: x, onChanged: (n) => v.value = n),
      ),
    );

class _Counted extends CustomPainter {
  int paints = 0;
  @override
  void paint(Canvas canvas, Size size) => paints++;
  @override
  bool shouldRepaint(_Counted old) => false;
}

void main() {
  for (final style in ['material', 'ios']) {
    testWidgets('a spinner or a running bar repaints only itself as it turns ($style)', (t) async {
      final beside = _Counted();
      await host(
          t,
          style,
          Column(mainAxisSize: MainAxisSize.min, children: [
            CustomPaint(painter: beside, size: const Size(200, 40)),
            const Spinner(size: 14),
            const SizedBox(width: 200, child: ProgressBar()),
          ]));
      final first = beside.paints;
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(beside.paints, first);
    });
  }


  testWidgets('iOS segments: a capsule whose thumb follows taps and a sliding finger', (t) async {
    final v = ValueNotifier('a');
    await host(t, 'ios', segments(v));
    expect(find.byType(SegmentedButton<String>), findsNothing);
    expect(t.getSize(find.byType(AppSegments<String>)).height, Glass.control);

    await t.tap(find.text('Failed'));
    await t.pumpAndSettle();
    expect(v.value, 'c');
    final thumb = find.byType(AnimatedPositioned);
    expect(t.getTopLeft(thumb).dx, closeTo(t.getTopLeft(find.byType(AppSegments<String>)).dx + Glass.inset + 2 * (300 - 2 * Glass.inset) / 3, .5));

    final g = await t.startGesture(t.getCenter(find.text('Failed')));
    await g.moveBy(const Offset(-40, 0));
    await g.moveBy(const Offset(-60, 0));
    await t.pump();
    expect(v.value, 'b');
    await g.moveBy(const Offset(-100, 0));
    await g.up();
    await t.pumpAndSettle();
    expect(v.value, 'a');
  });

  testWidgets('iOS segments tell screen readers which one is chosen', (t) async {
    final sem = t.ensureSemantics();
    final v = ValueNotifier('b');
    await host(t, 'ios', segments(v));
    expect(t.getSemantics(find.text('Saved')), matchesSemantics(label: 'Saved', isButton: true, isSelected: true, hasSelectedState: true, isInMutuallyExclusiveGroup: true, hasTapAction: true));
    expect(t.getSemantics(find.text('Queue')), matchesSemantics(label: 'Queue', isButton: true, hasSelectedState: true, isInMutuallyExclusiveGroup: true, hasTapAction: true));
    sem.dispose();
  });

  testWidgets('iOS segments size themselves when nothing gives them a width', (t) async {
    final v = ValueNotifier('a');
    await host(t, 'ios', UnconstrainedBox(child: AppSegments(segments: const [('a', 'Queue'), ('b', 'Saved'), ('c', 'Failed')], selected: v.value, onChanged: (_) {})));
    expect(t.takeException(), isNull);
    final w = t.getSize(find.byType(AppSegments<String>)).width;
    expect(w, greaterThan(3 * t.getSize(find.text('Failed')).width));
  });

  testWidgets('iOS segments jump when animations are off', (t) async {
    final v = ValueNotifier('a');
    await host(t, 'ios', segments(v));
    app.settings.set('theme.animations', false);
    await t.tap(find.text('Saved'));
    await t.pump();
    expect(t.widget<AnimatedPositioned>(find.byType(AnimatedPositioned)).duration, Duration.zero);
  });

  testWidgets('Material keeps its segmented button', (t) async {
    final v = ValueNotifier('a');
    await host(t, 'material', segments(v));
    expect(find.byType(SegmentedButton<String>), findsOneWidget);
    await t.tap(find.text('Saved'));
    await t.pump();
    expect(v.value, 'b');
  });

  testWidgets('iOS buttons are capsules: filled accent, or grey glass', (t) async {
    await host(t, 'ios', Column(mainAxisSize: MainAxisSize.min, children: [
      AppButton(Icons.play_arrow, 'Read', () {}),
      AppButton(null, 'Download', () {}, prominent: false),
    ]));
    for (final b in t.widgetList<FilledButton>(find.byWidgetPredicate((w) => w is FilledButton))) {
      expect(b.style!.shape!.resolve({}), isA<StadiumBorder>());
    }
    expect(t.getSize(find.widgetWithText(FilledButton, 'Read')).height, greaterThanOrEqualTo(Glass.control));
    expect(t.getSize(find.widgetWithText(FilledButton, 'Download')).height, greaterThanOrEqualTo(Glass.control));
  });

  testWidgets('Material buttons keep the theme’s shape', (t) async {
    await host(t, 'material', AppButton(Icons.play_arrow, 'Read', () {}));
    expect(t.widget<FilledButton>(find.byWidgetPredicate((w) => w is FilledButton)).style, isNull);
  });

  testWidgets('spinners: Apple’s activity indicator in the iOS style, Material’s ring otherwise', (t) async {
    final apple = find.byWidgetPredicate((w) => w.runtimeType.toString() == 'CupertinoActivityIndicator');
    await host(t, 'ios', const Spinner(size: 22));
    expect(apple, findsOneWidget);
    expect(t.getSize(find.byType(Spinner)), const Size.square(22));
    await host(t, 'material', const Spinner(size: 22));
    expect(apple, findsNothing);
    expect(t.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).strokeWidth, 2);
  });

  testWidgets('glass groups: a circle for one button, a capsule for several, frosted or solid', (t) async {
    await host(t, 'ios', Column(mainAxisSize: MainAxisSize.min, children: [
      GlassGroup([IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () {})]),
      GlassGroup([
        IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: () {}),
        IconButton(tooltip: 'Filter', icon: const Icon(Icons.filter_list), onPressed: () {}),
      ]),
    ]));
    final groups = find.byType(GlassGroup);
    expect(t.getSize(groups.first), const Size.square(Glass.control));
    expect(t.getSize(groups.last), const Size(2 * Glass.control, Glass.control));
    expect(find.byType(BackdropFilter), findsNWidgets(2));

    app.settings.set('nav.frosted', false);
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      home: Scaffold(body: Center(child: GlassGroup([IconButton(tooltip: 'More', icon: const Icon(Icons.more_horiz), onPressed: () {})]))),
    ));
    expect(find.byType(BackdropFilter), findsNothing);
  });
}
