import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

void main() {
  keepTimerWaiting();
  const fast = Duration(milliseconds: 30);

  test('a file: the code now, then each change', () async {
    final dir = await Directory.systemTemp.createTemp('dev');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/ext.js')..writeAsStringSync('v1');
    final seen = <String>[];
    final sub = watchExtension(f.path, interval: fast).listen((b) => seen.add(utf8.decode(b)));
    addTearDown(sub.cancel);
    await Future.delayed(fast * 10);
    f.writeAsStringSync('v2 is longer');
    await Future.delayed(fast * 10);
    f.writeAsStringSync('v2 is longer', flush: true); // same code, new time: nothing new
    await Future.delayed(fast * 10);
    expect(seen, ['v1', 'v2 is longer']);
  });

  test('a folder is packed again whenever a file in it changes', () async {
    final dir = await Directory.systemTemp.createTemp('dev');
    addTearDown(() => dir.delete(recursive: true));
    File('${dir.path}/extension.js').writeAsStringSync('var extension = {};');
    final data = File('${dir.path}/files/tags.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('[1]');
    final seen = <ExtensionPackage>[];
    final sub = watchExtension(dir.path, interval: fast).listen((b) => seen.add(ExtensionPackage.fromBytes(b)));
    addTearDown(sub.cancel);
    await Future.delayed(fast * 10);
    data.writeAsStringSync('[1, 2]');
    await Future.delayed(fast * 10);
    expect([for (final p in seen) utf8.decode(p.files['tags.json']!)], ['[1]', '[1, 2]']);
    expect(seen.last.code, 'var extension = {};');
  });

  test('a link: errors are reported once and polling goes on', () async {
    var body = 'a';
    var up = false;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) {
      r.response.statusCode = up ? 200 : 503;
      r.response.write(body);
      r.response.close();
    });
    final seen = <String>[], errors = <Object>[];
    final sub = watchExtension('http://127.0.0.1:${server.port}/ext.js', interval: fast).listen((b) => seen.add(utf8.decode(b)), onError: errors.add);
    addTearDown(sub.cancel);
    await Future.delayed(fast * 10);
    up = true;
    await Future.delayed(fast * 10);
    body = 'b';
    await Future.delayed(fast * 10);
    expect(errors, hasLength(1));
    expect(seen, ['a', 'b']);
  });

  test('where code under development may come from', () {
    expect(devUri('/tmp/x.js').scheme, 'file');
    expect(devUri('https://example.com/x.js').host, 'example.com');
    expect(devUri('http://192.168.1.20:8000/x.js').host, '192.168.1.20');
    expect(devUri('http://laptop.local/x.js').host, 'laptop.local');
    expect(() => devUri('http://example.com/x.js'), throwsArgumentError);
    expect(isLocalHost('172.20.0.1'), isTrue);
    expect(isLocalHost('172.32.0.1'), isFalse);
    expect(isLocalHost('fdroid.org'), isFalse);
    expect(isLocalHost('[::1]'), isTrue);
  });
}
