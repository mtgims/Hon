import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/secrets.dart';

Transport _platform() => DartTransport();

Transport Function()? _client(bool enabled) => enabled ? _platform : null;

void main() {
  // Hon's own requests (covers, pages, downloads) had a platform engine of their own beside the
  // extensions' shared one: two Cronet engines, each holding its memory for the life of the app.
  test("Hon's own requests go through the extensions' shared client", () async {
    final d = Directory.systemTemp.createTempSync('hon-shared');
    addTearDown(() => d.deleteSync(recursive: true));
    final app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false, platformTransport: _client);
    addTearDown(app.extensions.dispose);
    final shared = app.extensions.client(true);
    expect(shared, isNotNull);
    expect(identical(shared, _platform), isFalse, reason: 'the shared isolate runs it, not this one');
    expect(identical(app.net.platform, shared), isTrue);

    app.settings.set('net.cronet', false);
    expect(app.net.platform, isNull, reason: "Settings › Network still turns it off");
  });
}
