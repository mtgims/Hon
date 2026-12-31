import 'dart:io';
import 'dart:isolate';

import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';

const _code = '''
var extension = {
  manifest: { id: 'com.home', api: 1, name: 'Home', version: '1.0.0', hosts: ['site.test'] },
  search() { return { items: [{ id: '1', title: 'One' }] }; },
};
''';

/// What [Extensions] needs from a home, and a way to end it.
Future<(ExtensionHome, Isolate)> _open() async {
  final ready = ReceivePort();
  final isolate = await Isolate.spawn(serveExtensions, (ready.sendPort, null));
  return (ExtensionHome(await ready.first as SendPort), isolate);
}

void main() {
  Future<App> make(Future<ExtensionHome?> Function() open) async {
    final d = Directory.systemTemp.createTempSync('hon-home');
    addTearDown(() => d.deleteSync(recursive: true));
    final app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false, extensionHome: open);
    addTearDown(app.extensions.dispose);
    await app.extensions.installCode(_code);
    return app;
  }

  Future<List<String>> search(App app) async => [for (final g in (await app.sources['com.home']!.search(SearchQuery(text: 'x'))).items) g.title];

  test('the home opens for the first engine, once', () async {
    var opened = 0;
    final app = await make(() async {
      opened++;
      return (await _open()).$1;
    });
    expect(opened, 0, reason: 'opening Hon starts nothing');
    expect(await search(app), ['One']);
    await app.extensions.reconfigure();
    expect(await search(app), ['One']);
    expect(opened, 1);
  });

  test('extensions go on beside the app when the home ends', () async {
    late ExtensionHome home;
    late Isolate isolate;
    final app = await make(() async {
      (home, isolate) = await _open();
      return home;
    });
    expect(await search(app), ['One']);
    isolate.kill(priority: Isolate.immediate);
    await home.gone;
    expect(await search(app), ['One']);
  });

  test("extensions run beside the app when the home doesn't open", () async {
    final app = await make(() => throw const FileSystemException('no engine'));
    expect(await search(app), ['One']);
  });
}
