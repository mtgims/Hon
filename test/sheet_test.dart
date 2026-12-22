import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start, ChapterSource;
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

void main() {
  // A fling on the ⋯ menu's list didn't move the sheet: the list took the drag, so only the
  // handle could.
  testWidgets('a menu sheet closes when flung down from anywhere on it', (t) async {
    await start(t, size: const Size(412, 915));
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await t.pumpAndSettle();
    for (final from in ['A long running series', 'Copy link']) {
      for (final speed in [300.0, 3000.0]) {
        await t.tap(find.byIcon(Icons.more_vert).last);
        await t.pumpAndSettle();
        final on = find.descendant(of: find.byType(BottomSheet), matching: find.text(from));
        expect(on, findsOneWidget);
        await t.flingFrom(t.getCenter(on), const Offset(0, 300), speed);
        await t.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing, reason: 'flung from "$from" at $speed');
      }
    }
  });

  // Closing the ⋯ sheet over ONE PIECE dropped frames: the shell rebuilt as its route became
  // current again, gave each section a new Navigator, and Flutter then rebuilt every page in it.
  testWidgets('closing a sheet, or changing a setting, leaves the pages under it alone', (t) async {
    await start(t, size: const Size(412, 915));
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await t.pumpAndSettle();
    var built = 0;
    debugOnRebuildDirtyWidget = (e, _) => e.widget is DetailScreen ? built++ : null;
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await t.tap(find.byIcon(Icons.more_vert).last);
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(built, 0, reason: 'the series page under the sheet was built again');
    // Once for what it depends on (the theme is made again), not once more per route.
    app.settings.set('grid.gap', 9.0);
    await t.pumpAndSettle();
    expect(built, lessThanOrEqualTo(1));
  });

  // Swiping back from a series opened in Search showed a back arrow in Search's bar behind it,
  // as if Search itself could go back.
  testWidgets('a back swipe leaves the page in place unless the shrinking page is turned on', (t) async {
    await start(t, size: const Size(412, 915));
    app.settings.set('theme.animations', true);
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    app.settings.nav = [...app.settings.nav, 'search'];
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await t.pumpAndSettle();
    final page = t.getRect(find.byType(DetailScreen));
    Future<void> gesture(String method, [Object? args]) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
    await gesture('startBackGesture', {'touchOffset': [10.0, 400.0], 'progress': 0.0, 'swipeEdge': 0});
    await t.pump();
    for (var i = 1; i <= 5; i++) {
      await gesture('updateBackGestureProgress', {'touchOffset': [10.0 + i * 40, 400.0], 'progress': i / 10, 'swipeEdge': 0});
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(t.getRect(find.byType(DetailScreen)), page, reason: 'the page shrank under the swipe');
    expect(find.byType(SearchScreen), findsNothing);
    await gesture('commitBackGesture');
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing, reason: 'the swipe still goes back');
    expect(find.byType(SearchScreen), findsOneWidget);
  });

  testWidgets("back from a series leaves no back arrow in Search's bar", (t) async {
    await start(t, size: const Size(412, 915));
    app.settings.set('theme.animations', true);
    app.settings.set('theme.predictiveBack', true);
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    final arrow = find.descendant(of: find.byType(SearchScreen), matching: find.byType(BackButton));
    expect(arrow, findsNothing);
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await t.pumpAndSettle();
    Future<void> gesture(String method, [Object? args]) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
    await gesture('startBackGesture', {'touchOffset': [10.0, 400.0], 'progress': 0.0, 'swipeEdge': 0});
    await t.pump();
    for (var i = 1; i <= 5; i++) {
      await gesture('updateBackGestureProgress', {'touchOffset': [10.0 + i * 40, 400.0], 'progress': i / 10, 'swipeEdge': 0});
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(SearchScreen), findsOneWidget, reason: 'seen behind the page being swiped away');
    expect(arrow, findsNothing, reason: 'during the swipe');
    await gesture('commitBackGesture');
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(DetailScreen), findsNothing);
    expect(arrow, findsNothing);
  });

  // Before its cover arrived, a gallery's title sat where the cover goes, then jumped aside.
  testWidgets("the title beside the cover doesn't move while the cover loads", (t) async {
    await start(t, size: const Size(412, 915));
    app.settings.set('detail.cover', 'side');
    app.sources['ch'] = _AsIs();
    final g = Gallery(source: 'ch', id: 'late', title: 'Slow cover', thumb: 'http://127.0.0.1:9/never.jpg', pages: 3);
    await t.pumpWidget(MaterialApp(home: DetailScreen(g)));
    await t.pump(const Duration(milliseconds: 100));
    final title = find.byWidgetPredicate((w) => w is SelectableText && w.data == 'Slow cover');
    expect(t.getTopLeft(title).dx, greaterThan(20 + 118 + 16 - 1), reason: 'the cover keeps its place while it loads');
    expect(t.getSize(find.byType(Image).last).width, 118);
  });
}

class _AsIs extends ChapterSource {
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g;
}
