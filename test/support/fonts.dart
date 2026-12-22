// Text that's measured to decide a layout needs real letters, not the test font's squares,
// where every character is as wide as it is tall. The iOS theme asks for Apple's fonts; Roboto
// stands in under their names.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _fonts = '${File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path}/bin/cache/artifacts/material_fonts';
var _loaded = false;
Future<void> realFonts(WidgetTester t) => t.runAsync(() async {
      if (_loaded) return;
      _loaded = true;
      Future<ByteData> f(String w) async => ByteData.sublistView(await File('$_fonts/Roboto-$w.ttf').readAsBytes());
      for (final family in ['Roboto', 'CupertinoSystemDisplay', 'CupertinoSystemText', '.SF UI Display', '.SF UI Text']) {
        final l = FontLoader(family);
        for (final w in ['Regular', 'Medium', 'Bold']) {
          l.addFont(f(w));
        }
        await l.load();
      }
    });

