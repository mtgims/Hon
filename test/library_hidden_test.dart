import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/navigation.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_audit_test.dart' show boot, configs, settle;

void main() {
  testWidgets("downloads that go while another section shows leave the screen reader's tree whole", (t) async {
    final semantics = t.ensureSemantics();
    await boot(t, configs.firstWhere((c) => c.name == 'android'));
    nav.go('downloads');
    await settle(t);
    nav.go('library');
    await settle(t);
    expect(app.library.items, isNotEmpty);
    // The made-up titles have no files.
    await t.runAsync(() => app.library.startEmpty());
    await settle(t);
    expect(app.library.items, isEmpty);
    expect(t.takeException(), isNull);
    nav.go('downloads');
    await settle(t);
    expect(find.textContaining('Nothing saved in').hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    semantics.dispose();
  });
}
