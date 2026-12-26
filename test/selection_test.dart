import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a selected title that goes by another name stays selected, and one that is gone does not', (t) async {
    final s = Selection()..order = ['a', 'b', 'c'];
    addTearDown(s.dispose);
    s
      ..toggle('a')
      ..toggle('b');
    s.list(['a2', 'c'], moved: (gone) => gone == 'a' ? 'a2' : null);
    await t.pumpWidget(const SizedBox());
    expect(s.keys, {'a2'});
  });
}
