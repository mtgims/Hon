import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start;

// On tablets and in the iOS style a menu is a popover: it has to open next to what was
// touched and grow out of it, not sit over the page.

/// The open popover's card, and the point it grows from.
(Rect, Offset) popover(WidgetTester t, String item) {
  final card = find.ancestor(of: find.text(item), matching: find.byWidgetPredicate((w) => w is Material && w.elevation == 14));
  final grow = t.widget<ScaleTransition>(find.ancestor(of: find.text(item), matching: find.byType(ScaleTransition)).first);
  final size = t.view.physicalSize / t.view.devicePixelRatio;
  final a = grow.alignment;
  return (t.getRect(card.first), Offset((a.x + 1) / 2 * size.width, (a.y + 1) / 2 * size.height));
}

void expectNextTo(WidgetTester t, String item, Rect control) {
  final (card, from) = popover(t, item);
  expect(card.top >= control.bottom - 1 || card.bottom <= control.top + 1, isTrue,
      reason: 'right above or below the control: card $card, control $control');
  expect(card.left < control.right && card.right > control.left, isTrue, reason: 'lined up with it');
  expect((from - control.center).distance, lessThan(1), reason: 'grows out of it');
}

void main() {
  for (final (name, size, style) in const [
    ('iPhone', Size(390, 844), 'ios'),
    ('tablet', Size(1024, 768), 'auto'),
    ('iPad in the iOS style', Size(820, 1180), 'ios'),
  ]) {
    testWidgets('menus open from what was touched: $name', (t) async {
      await start(t, size: size);
      app.settings
        ..set('ui.style', style)
        ..nav = ['history', 'home', 'search'];
      app.history.record(Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();

      // A card's long press: next to the card.
      final cardRect = t.getRect(find.ancestor(of: find.text('Gallery 1'), matching: find.byType(InkWell)).first);
      await t.longPress(find.text('Gallery 1'));
      await t.pumpAndSettle();
      final (card, _) = popover(t, 'Details');
      expect(card.overlaps(cardRect.deflate(1)), isFalse, reason: 'beside the card, not over it');
      await t.tapAt(const Offset(4, 4));
      await t.pumpAndSettle();

      // The gallery page's ⋮: right below it, lined up with its right edge.
      await t.tap(find.text('Gallery 1'));
      await t.pumpAndSettle();
      final more = t.getRect(find.byTooltip('More'));
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      expectNextTo(t, 'Add to library', more);
      expect(popover(t, 'Add to library').$1.right, closeTo(more.right, 13), reason: 'right edge at the button, or the screen margin');

      // Opening one with the page's context is a mistake the tests catch.
      await t.tapAt(const Offset(4, 400));
      await t.pumpAndSettle();
      await expectLater(showActions(t.element(find.byType(Scaffold).first), [MenuAct('Something', () {})]), throwsAssertionError);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (name, size, style, bar) in const [
    ('iPhone', Size(390, 844), 'ios', 'auto'),
    ('tablet, Material bar at the bottom', Size(1024, 768), 'auto', 'bottom'),
  ]) {
    testWidgets("the bar's More opens from More: $name", (t) async {
      await start(t, size: size);
      // The default sections don't all fit, so More is there.
      app.settings
        ..set('ui.style', style)
        ..set('nav.style', bar);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final more = t.getRect(find.text('More'));
      await t.tap(find.text('More'));
      await t.pumpAndSettle();
      final (card, from) = popover(t, 'Customize this bar');
      expect(card.bottom <= more.top || card.top >= more.bottom, isTrue, reason: 'above or below the bar');
      expect(card.left < more.right && card.right > more.left, isTrue, reason: 'over More');
      expect(from.dx, closeTo(more.center.dx, 2), reason: 'grows out of More');
      await t.pumpWidget(const SizedBox());
    });
  }
}
