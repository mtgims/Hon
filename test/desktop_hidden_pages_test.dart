import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/platform/web_views.dart';

void main() {
  testWidgets('a hidden page for a check loads images, one for a script does not', (t) async {
    final opened = <Map<Object?, Object?>>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(DesktopWeb.ch, (c) async {
      if (c.method == 'open') opened.add(c.arguments as Map);
      return opened.length;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(DesktopWeb.ch, null));
    final url = Uri.parse('https://site.test/');
    await hiddenPage(check: true).open(url, null);
    await hiddenPage().open(url, null);
    expect([for (final o in opened) (o['hidden'], o['images'])], [(true, true), (true, false)]);
  }, skip: !Platform.isLinux && !Platform.isWindows);
}
