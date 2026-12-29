import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/platform/binding.dart';

void main() {
  test("Flutter's own animations are cut short when Hon's are", () {
    HonBinding.ensureInitialized();
    expect(SemanticsBinding.instance.disableAnimations, isFalse);
    var still = true;
    HonBinding.still = () => still;
    addTearDown(() => HonBinding.still = null);
    expect(SemanticsBinding.instance.disableAnimations, isTrue);
    still = false;
    expect(SemanticsBinding.instance.disableAnimations, isFalse);
  });
}
