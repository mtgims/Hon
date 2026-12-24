import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/blacklist_screen.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start;

Future<void> back(WidgetTester t, String kind) async {
  if (kind == 'button') {
    await t.binding.handlePopRoute();
    return;
  }
  final e = {'touchOffset': [2.0, 400.0], 'progress': 0.0, 'swipeEdge': 0};
  await gesture(t, 'startBackGesture', e);
  await gesture(t, 'updateBackGestureProgress', {...e, 'progress': .6});
  await gesture(t, 'commitBackGesture');
}

Future<void> gesture(WidgetTester t, String method, [Object? args]) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
}

void main() {
  testWidgets("a title's page doesn't offer to open itself; its card's menu does", (t) async {
    await start(t);
    app.settings.nav = ['history', 'home', 'search', 'settings'];
    app.history.record(Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9), 0);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.longPress(find.text('Gallery 1'));
    await t.pumpAndSettle();
    await t.tap(find.text('Details'));
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsOneWidget);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    expect(find.text('Add to library'), findsOneWidget, reason: 'menu open');
    expect(find.text('Details'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final kind in ['button', 'swipe']) {
    testWidgets('back closes the gallery menu first: $kind', (t) async {
      await start(t);
      // Animations on: the page transition is what listens for Android's back swipe.
      app.settings
        ..set('theme.animations', true)
        ..nav = ['history', 'home', 'search', 'settings'];
      app.history.record(Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 1'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      expect(find.text('Add to library'), findsOneWidget, reason: 'menu open');
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.text('Add to library'), findsNothing, reason: 'menu closed');
      expect(find.byTooltip('More'), findsOneWidget, reason: 'still on the gallery page');
      // The next Back leaves the page as usual.
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.byTooltip('More'), findsNothing, reason: 'back on History');
      expect(find.text('Gallery 1'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('back closes a card menu first, in a later section: $kind', (t) async {
      await start(t);
      app.settings
        ..set('theme.animations', true)
        ..nav = ['home', 'history', 'search', 'settings'];
      app.history.record(Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('History').last);
      await t.pumpAndSettle();
      await t.longPress(find.text('Gallery 1'));
      await t.pumpAndSettle();
      expect(find.text('Details'), findsOneWidget, reason: 'menu open');
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.text('Details'), findsNothing, reason: 'menu closed');
      expect(find.text('Gallery 1'), findsOneWidget, reason: 'still in History');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('back closes a dialog and the iOS-style popover over a section page first: $kind', (t) async {
      await start(t);
      app.settings
        ..set('theme.animations', true)
        ..nav = ['history', 'home', 'search', 'settings'];
      app.history.record(Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 1'));
      await t.pumpAndSettle();

      showDialog<void>(context: t.element(find.byTooltip('More')), builder: (_) => const AlertDialog(title: Text('A dialog')));
      await t.pumpAndSettle();
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.text('A dialog'), findsNothing);
      expect(find.byTooltip('More'), findsOneWidget, reason: 'still on the gallery page');

      app.settings.set('ui.style', 'ios');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      expect(find.text('Add to library'), findsOneWidget, reason: 'popover open');
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.text('Add to library'), findsNothing);
      expect(find.byTooltip('More'), findsOneWidget, reason: 'still on the gallery page');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('back closes a dropdown in the rule editor before the editor: $kind', (t) async {
      await start(t);
      app.settings
        ..set('theme.animations', true)
        ..nav = ['blacklist', 'home', 'search', 'settings'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      editRule(t.element(find.byType(Scaffold).first), BlRule(pattern: 'x'));
      await t.pumpAndSettle();
      await t.tap(find.byType(DropdownButtonFormField<BlField>));
      await t.pumpAndSettle();
      expect(find.text('Uploader'), findsWidgets, reason: 'list open');
      final before = find.text('Uploader').evaluate().length;
      await back(t, kind);
      await t.pumpAndSettle();
      expect(find.text('Filter rule'), findsOneWidget, reason: 'the editor stays, with what was typed');
      expect(find.text('Uploader').evaluate().length, lessThan(before), reason: 'list closed');
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (name, size, layout, style) in const [
    ('desktop', Size(1400, 860), 'desktop', 'auto'),
    ('desktop', Size(640, 700), 'desktop', 'auto'),
    ('phone', Size(390, 844), 'touch', 'material'),
    ('iPhone', Size(390, 844), 'touch', 'ios'),
    ('tablet', Size(1024, 768), 'touch', 'auto'),
  ]) {
    testWidgets('rule editor dropdowns: $name ${size.width.toInt()}px', (t) async {
      await start(t, size: size);
      app.settings
        ..set('ui.layout', layout)
        ..set('ui.style', style)
        ..nav = ['blacklist', 'home', 'search', 'settings'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final before = app.settings.rules.length;
      editRule(t.element(find.byType(Scaffold).first), BlRule(pattern: 'someone'));
      await t.pumpAndSettle();
      await t.tap(find.byType(DropdownButtonFormField<BlField>));
      await t.pumpAndSettle();
      await t.tap(find.text('Uploader').last);
      await t.pumpAndSettle();
      await t.tap(find.byType(DropdownButtonFormField<BlMatch>));
      await t.pumpAndSettle();
      await t.tap(find.text('Contains').last);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(app.settings.rules.length, before + 1);
      final r = app.settings.rules.last;
      expect((r.field, r.match, r.pattern), (BlField.uploader, BlMatch.contains, 'someone'));
      await t.pumpWidget(const SizedBox());
    });
  }
  testWidgets('rule editor labels stay whole when it scrolls, as with a keyboard open', (t) async {
    await start(t, size: const Size(392, 850));
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    app.settings
      ..set('ui.layout', 'touch')
      ..nav = ['blacklist', 'home', 'search', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    editRule(t.element(find.byType(Scaffold).first), BlRule(pattern: ''));
    await t.pumpAndSettle();
    final scrollView = find.descendant(of: find.byType(AlertDialog), matching: find.byType(SingleChildScrollView));
    final position = Scrollable.of(t.element(find.text('What to check'))).position;
    expect(position.maxScrollExtent, greaterThan(0), reason: 'the editor scrolls with the keyboard open');
    position.jumpTo(0);
    await t.pump();
    final scroll = t.getRect(scrollView);
    final label = t.getRect(find.text('What to check'));
    expect(label.top, greaterThanOrEqualTo(scroll.top), reason: 'the label is cut off by the top of the scroll view');
    final field = t.getRect(find.byType(DropdownButtonFormField<BlField>));
    final pattern = t.getRect(find.byType(TextFormField).first);
    expect(field.width, pattern.width, reason: 'as wide as the fields below on a phone');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
