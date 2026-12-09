// Android style reader on the owner's phone (text at 1.25×): the tools' labels ran into each
// other ("Left to right" / "Whole page").
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_ios_test.dart' show open;

void main() {
  testWidgets('Android reader tools: labels keep apart at 1.25× text', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await open(t, style: 'material');
    final labels = <Rect>[];
    for (final name in ['Left to right', 'Whole page', 'One page', 'Rotation', 'Auto']) {
      final f = find.text(name);
      if (f.evaluate().isEmpty) continue;
      final r = f.evaluate().single.renderObject! as RenderParagraph;
      // The text as drawn, not its box.
      final lines = r.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: name.length));
      final box = lines.fold<Rect>(lines.first.toRect(), (a, b) => a.expandToInclude(b.toRect()));
      labels.add(box.shift(r.localToGlobal(Offset.zero)));
    }
    expect(labels.length, greaterThanOrEqualTo(4));
    labels.sort((a, b) => a.left.compareTo(b.left));
    for (var i = 1; i < labels.length; i++) {
      expect(labels[i].left - labels[i - 1].right, greaterThanOrEqualTo(6), reason: 'gap before label $i');
    }
    await t.pumpWidget(const SizedBox());
  });
}
