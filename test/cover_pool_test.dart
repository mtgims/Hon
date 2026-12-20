import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

void main() {
  testWidgets('covers load a few at a time, newest first; one gone from the screen before its turn is never fetched, and is when it comes back', (t) async {
    await start(t);
    // flutter_test answers every HttpClient request with 400; this one talks to a real server.
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    final png = img.encodePng(img.Image(width: 2, height: 3));
    final asked = <String>[];
    final gates = <String, Completer<void>>{};
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(r.uri.path);
        await (gates[r.uri.path] ??= Completer<void>()).future;
        r.response
          ..headers.contentType = ContentType('image', 'png')
          ..add(png);
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    String url(int i) => 'http://127.0.0.1:${server.port}/c$i.png';
    Widget covers(Iterable<int> shown) => Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [for (final i in shown) SizedBox(key: ValueKey(i), width: 20, height: 30, child: Image(image: AppImage.url(url(i))))]));
    Future<void> settleFor(int ms) async {
      for (var i = 0; i < ms ~/ 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
    }

    Future<void> until(bool Function() test) async {
      for (var i = 0; i < 300 && !test(); i++) {
        await settleFor(10);
      }
    }

    await t.pumpWidget(covers([0, 1, 2, 3, 4, 5]));
    await until(() => asked.length == 3);
    await settleFor(150);
    expect(asked, unorderedEquals(['/c0.png', '/c1.png', '/c2.png']), reason: 'three at once');

    await t.pumpWidget(covers([0, 1, 2, 5]));
    for (final p in ['/c0.png', '/c1.png', '/c2.png']) {
      (gates[p] ??= Completer<void>()).complete();
    }
    await until(() => asked.length == 4);
    await settleFor(150);
    expect(asked.skip(3), ['/c5.png'], reason: 'the newest; 3 and 4 left the screen before their turn');

    gates['/c5.png']!.complete();
    for (final p in ['/c3.png', '/c4.png']) {
      (gates[p] ??= Completer<void>()).complete();
    }
    await t.pumpWidget(covers([3]));
    await until(() => asked.contains('/c3.png'));
    expect(asked, contains('/c3.png'), reason: 'shown again, so asked for again');
    expect(asked, isNot(contains('/c4.png')));
    await until(() => t.widget<RawImage>(find.byType(RawImage)).image != null);
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });

  testWidgets('a cover that failed is asked for again when it is shown again, not kept broken', (t) async {
    await start(t);
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    final png = img.encodePng(img.Image(width: 2, height: 3));
    var asked = 0;
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked++;
        if (asked <= 3) {
          r.response.statusCode = 404;
        } else {
          r.response
            ..headers.contentType = ContentType('image', 'png')
            ..add(png);
        }
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    final url = 'http://127.0.0.1:${server.port}/c.png';
    Widget cover() => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
            child: SizedBox(
                width: 20,
                height: 30,
                child: Builder(builder: (c) => Image(image: BoxImage.of(c, AppImage.url(url), const Size(20, 30), BoxFit.cover), errorBuilder: (_, _, _) => const Text('broken'))))));
    Future<void> until(bool Function() test) async {
      for (var i = 0; i < 300 && !test(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    await t.pumpWidget(cover());
    await until(() => find.text('broken').evaluate().isNotEmpty);
    expect(find.text('broken'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
    await t.pumpWidget(cover());
    await until(() => t.widget<RawImage>(find.byType(RawImage)).image != null);
    expect(asked, 4, reason: 'three tries refused, then asked again when shown again');
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });
}
