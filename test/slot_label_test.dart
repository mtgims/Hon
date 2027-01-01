import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  // The test font's letters are as wide as they're high.
  Future<RenderParagraph> lay(WidgetTester t, String text, double width, {int lines = 2}) async {
    await t.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: SizedBox(width: width, child: SlotLabel(text, style: const TextStyle(fontSize: 10), maxLines: lines)))));
    return t.renderObject(find.byType(RichText));
  }

  testWidgets('a label that needs a line more than it has is drawn smaller', (t) async {
    // "Left to" over "right": 70 wide, and its longest word is 50.
    final whole = await lay(t, 'Left to right', 52);
    expect(whole.didExceedMaxLines, isFalse);
    expect(whole.size.width, closeTo(70, 2));
    expect(t.getRect(find.byType(SlotLabel)).width, lessThanOrEqualTo(52));
  });

  testWidgets('one that fits stays as it is', (t) async {
    expect((await lay(t, 'Left to right', 75)).size.width, closeTo(75, 5));
  });

  testWidgets('one of a single line is cut at its end', (t) async {
    expect((await lay(t, 'Left to right', 75, lines: 1)).didExceedMaxLines, isTrue);
  });
}
