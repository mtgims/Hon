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
      // The words as drawn: not the paragraph's box, nor the space a line ends in.
      final words = [
        for (final m in RegExp(r'\S+').allMatches(name)) ...r.getBoxesForSelection(TextSelection(baseOffset: m.start, extentOffset: m.end)),
      ];
      final box = words.fold<Rect>(words.first.toRect(), (a, b) => a.expandToInclude(b.toRect()));
      labels.add(MatrixUtils.transformRect(r.getTransformTo(null), box));
    }
    expect(labels.length, greaterThanOrEqualTo(4));
    labels.sort((a, b) => a.left.compareTo(b.left));
    for (var i = 1; i < labels.length; i++) {
      expect(labels[i].left - labels[i - 1].right, greaterThanOrEqualTo(6), reason: 'gap before label $i');
    }
    await t.pumpWidget(const SizedBox());
  });
}
