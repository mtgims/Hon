import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start;

// The menus of computers.

final menu = find.byWidgetPredicate((w) => w is Material && w.elevation == 8);
Finder row(String name) => find.descendant(of: menu, matching: find.widgetWithText(InkWell, name));

Future<void> show(WidgetTester t, Widget body) async {
  await start(t, size: const Size(1000, 700));
  app.settings
    ..set('ui.layout', 'desktop')
    ..set('theme.motion', 'on');
  await t.pumpWidget(MaterialApp(home: Scaffold(body: body)));
  await t.pump();
}

Future<void> click(WidgetTester t, Offset at, {int buttons = kPrimaryButton}) async {
  await t.tapAt(at, kind: PointerDeviceKind.mouse, buttons: buttons);
  await t.pump();
  await t.pump();
}

Widget button(String name, {void Function(String)? picked}) => MenuButton(Icons.tune, name, label: name, () => [
      for (final c in ['Apple', 'Banana', 'Blueberry', 'Cherry']) MenuAct('$name $c', () => picked?.call(c), checked: c == 'Banana'),
    ]);

void main() {
  testWidgets("a menu opens under its button, from the button's left edge", (t) async {
    await show(t, Align(alignment: const Alignment(.4, -1), child: button('Mode')));
    final at = t.getRect(find.byType(TextButton));
    expect(at.center.dx, greaterThan(500), reason: 'in the right half of the window');
    await click(t, at.center);
    final m = t.getRect(menu);
    expect(m.left, at.left);
    expect(m.top, at.bottom + 4);
  });

  testWidgets('a menu that would leave the window ends where its button does', (t) async {
    await show(t, Align(alignment: Alignment.topRight, child: Padding(padding: const EdgeInsets.only(right: 20), child: button('Mode'))));
    await click(t, t.getCenter(find.byType(TextButton)));
    expect(t.getRect(menu).right, 980);
  });

  testWidgets('a menu at the bottom opens over its button', (t) async {
    await show(t, Align(alignment: Alignment.bottomLeft, child: button('Mode')));
    final at = t.getRect(find.byType(TextButton));
    await click(t, at.center);
    expect(t.getRect(menu).bottom, at.top - 4);
  });

  testWidgets('a choice field opens a menu as wide as itself, at once, never over it', (t) async {
    var now = 60;
    await show(t, StatefulBuilder(
      builder: (_, set) => Align(
        alignment: const Alignment(.8, -.5),
        child: SizedBox(
          width: 275,
          child: ChoiceField(value: now, choices: {for (var i = 0; i < 100; i++) i: 'Choice $i'}, onPicked: (v) => set(() => now = v)),
        ),
      ),
    ));
    final field = t.getRect(find.byType(InputDecorator));
    await click(t, field.center);
    final m = t.getRect(menu);
    expect((m.left, m.width), (field.left, 275));
    expect(m.top, field.bottom + 4);
    expect(m.bottom, 692);
    expect(row('Choice 60').hitTestable(), findsOneWidget, reason: 'the choice made is in sight');
    await t.pump(const Duration(seconds: 1));
    expect(t.getRect(menu), m);
    await click(t, t.getCenter(row('Choice 61')));
    expect(menu, findsNothing);
    expect(find.text('Choice 61'), findsOneWidget);
  });

  testWidgets('with a menu open, a click on another button opens its menu; on its own, closes it', (t) async {
    await show(t, Align(alignment: Alignment.topLeft, child: Row(children: [button('Mode'), const SizedBox(width: 300), button('Fit')])));
    final mode = t.getCenter(find.text('Mode')), fit = t.getCenter(find.text('Fit'));
    await click(t, mode);
    expect(row('Mode Apple'), findsOneWidget);
    await click(t, fit);
    await t.pump();
    expect(row('Mode Apple'), findsNothing);
    expect(row('Fit Apple'), findsOneWidget);
    await click(t, fit);
    await t.pump();
    expect(menu, findsNothing);
  });

  testWidgets('a click beside an open menu only closes it', (t) async {
    var clicks = 0;
    await show(t, Stack(children: [
      Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => clicks++)),
      Align(alignment: Alignment.topLeft, child: button('Mode')),
    ]));
    await click(t, t.getCenter(find.text('Mode')));
    await click(t, const Offset(700, 500));
    await t.pump();
    expect(menu, findsNothing);
    expect(clicks, 0);
  });

  testWidgets('the arrow keys go on from the choice made, and a letter goes to what starts with it', (t) async {
    final picked = <String>[];
    Future<void> press(LogicalKeyboardKey k, [String? c]) async {
      await t.sendKeyEvent(k, character: c);
      await t.pump();
    }

    await show(t, Align(alignment: Alignment.topLeft, child: MenuButton(Icons.tune, 'Fruit', label: 'Fruit', () => [
          for (final c in ['Apple', 'Banana', 'Blueberry', 'Cherry']) MenuAct(c, () => picked.add(c), checked: c == 'Banana'),
        ])));
    Future<void> opened() => click(t, t.getCenter(find.text('Fruit')));
    await opened();
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.enter);
    await opened();
    await press(LogicalKeyboardKey.keyB, 'b');
    await press(LogicalKeyboardKey.enter);
    await opened();
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.enter);
    expect(picked, ['Blueberry', 'Blueberry', 'Cherry']);
    await opened();
    await press(LogicalKeyboardKey.escape);
    await t.pump();
    expect(menu, findsNothing);
  });

  Color? lit(WidgetTester t, String name) =>
      (t.widget<Container>(find.descendant(of: row(name), matching: find.byType(Container)).first).decoration! as BoxDecoration).color;

  testWidgets('opened by a click no row is lit until the pointer is on it, and then at once', (t) async {
    await show(t, Align(alignment: Alignment.topLeft, child: button('Mode')));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: t.getCenter(find.text('Mode')));
    await mouse.down(t.getCenter(find.text('Mode')));
    await mouse.up();
    await t.pump();
    await t.pump();
    expect(menu, findsOneWidget);
    for (var i = 0; i < 30; i++) {
      for (final c in ['Apple', 'Banana', 'Blueberry', 'Cherry']) {
        expect(lit(t, 'Mode $c'), isNull);
      }
      await t.pump(const Duration(milliseconds: 16));
    }
    await mouse.moveTo(t.getCenter(row('Mode Cherry')));
    await t.pump();
    expect(lit(t, 'Mode Cherry'), isNotNull);
    await mouse.moveTo(t.getCenter(row('Mode Apple')));
    await t.pump();
    expect(lit(t, 'Mode Cherry'), isNull);
    expect(lit(t, 'Mode Apple'), isNotNull);
  });

  testWidgets('a row goes dark when the pointer leaves the menu, unless the keys lit it', (t) async {
    await show(t, Align(alignment: Alignment.topLeft, child: button('Mode')));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: t.getCenter(find.text('Mode')));
    await mouse.down(t.getCenter(find.text('Mode')));
    await mouse.up();
    await t.pump();
    await t.pump();
    await mouse.moveTo(t.getCenter(row('Mode Cherry')));
    await t.pump();
    expect(lit(t, 'Mode Cherry'), isNotNull);
    await mouse.moveTo(const Offset(900, 600));
    await t.pump();
    for (final c in ['Apple', 'Banana', 'Blueberry', 'Cherry']) {
      expect(lit(t, 'Mode $c'), isNull);
    }
    // The keys still work from there.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(lit(t, 'Mode Blueberry'), isNotNull, reason: 'the one after the choice made');
    await mouse.moveTo(const Offset(800, 500));
    await t.pump();
    expect(lit(t, 'Mode Blueberry'), isNotNull);
  });

  testWidgets('names start at the edge where no row has an icon or a check, and a short menu is narrow', (t) async {
    await show(t, Align(alignment: Alignment.topLeft, child: MenuButton(Icons.more_vert, 'More', () => [MenuAct('Copy', () {}), MenuAct('Move', () {})])));
    await click(t, t.getCenter(find.byType(IconButton)));
    final m = t.getRect(menu);
    expect(t.getRect(find.text('Copy')).left - m.left, lessThan(20));
    expect(m.width, 140);
  });

  testWidgets('opened by a key the choice made is lit from the first frame', (t) async {
    await show(t, Align(alignment: Alignment.topLeft, child: button('Mode')));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(lit(t, 'Mode Banana'), isNotNull);
    await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(menu, findsOneWidget);
  });

  testWidgets('a field picked with the mouse is not marked as the place of the keys; with Tab it is', (t) async {
    var now = 'a';
    await show(t, StatefulBuilder(
      builder: (_, set) => SizedBox(
          width: 300, child: ChoiceField(value: now, choices: const {'a': 'First', 'b': 'Second'}, onPicked: (v) => set(() => now = v))),
    ));
    bool marked() => t.widget<InputDecorator>(find.byType(InputDecorator)).isFocused;
    await click(t, t.getCenter(find.byType(InputDecorator)));
    expect(marked(), isFalse);
    expect(t.widget<InputDecorator>(find.byType(InputDecorator)).isHovering, isTrue, reason: 'it looks the same with its menu open');
    await click(t, t.getCenter(row('Second')));
    await t.pump();
    expect(find.text('Second'), findsOneWidget);
    expect(marked(), isFalse);
    await t.pumpWidget(const SizedBox());
    await show(t, SizedBox(width: 300, child: ChoiceField(value: 'a', choices: const {'a': 'First'}, onPicked: (_) {})));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(marked(), isTrue);
  });

  testWidgets('a right click has the menu at the pointer', (t) async {
    await show(t, Builder(
      builder: (c) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (d) => showActions(c, at: d.globalPosition, [MenuAct('Open', () {})]),
      ),
    ));
    await click(t, const Offset(600, 300), buttons: kSecondaryButton);
    expect(t.getRect(menu).topLeft, const Offset(600, 300));
  });
}
