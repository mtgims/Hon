import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/gallery_card.dart';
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

  testWidgets("a hidden page's covers not drawn yet are left for the ones in sight, and asked for once it shows", (t) async {
    await start(t);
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
    app.covers.setLimit(1);
    Gallery g(String name) => Gallery(source: 'site', id: name, title: name, thumb: 'http://127.0.0.1:${server.port}/$name.png');
    Widget card(String name) => SizedBox(width: 20, height: 30, child: GalleryCover(g(name), width: 20));
    // The library, in a section that isn't on screen, then the page in sight.
    Widget page({required bool libraryShown}) => MaterialApp(
        home: Row(children: [
          TickerMode(enabled: libraryShown, child: Column(children: [card('lib1'), card('lib2')])),
          Column(children: [card('seen1'), card('seen2')]),
        ]));
    Future<void> until(bool Function() test) async {
      for (var i = 0; i < 300 && !test(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
    }

    await t.pumpWidget(page(libraryShown: false));
    await until(() => asked.isNotEmpty);
    (gates['/seen1.png'] ??= Completer<void>()).complete();
    await until(() => asked.length >= 2);
    (gates['/seen2.png'] ??= Completer<void>()).complete();
    await until(() => app.covers.running + app.covers.waiting == 0);
    expect(asked, ['/seen1.png', '/seen2.png'], reason: 'nothing for the hidden library');

    for (final n in ['lib1', 'lib2']) {
      gates['/$n.png'] = Completer<void>()..complete();
    }
    await t.pumpWidget(page(libraryShown: true));
    await until(() => asked.length == 4);
    expect(asked.skip(2), unorderedEquals(['/lib1.png', '/lib2.png']), reason: 'asked for once the library shows');
    await until(() => app.covers.running + app.covers.waiting == 0);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });

  testWidgets('a cover that failed waits to try again without holding back the covers after it', (t) async {
    await start(t);
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    final png = img.encodePng(img.Image(width: 2, height: 3));
    final asked = <String>[];
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(r.uri.path);
        if (r.uri.path == '/dead.png') {
          r.response.statusCode = 503;
        } else {
          r.response
            ..headers.contentType = ContentType('image', 'png')
            ..add(png);
        }
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    app.covers.setLimit(1);
    String url(String n) => 'http://127.0.0.1:${server.port}/$n.png';
    await t.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [
          for (final n in ['dead', 'fine'])
            SizedBox(width: 20, height: 30, child: CoverImage(AppImage.url(url(n)), errorBuilder: (_, _, _) => const SizedBox())),
        ])));
    for (var i = 0; i < 300 && !asked.contains('/fine.png'); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
    expect(asked.take(2), ['/dead.png', '/fine.png'], reason: 'the next cover goes while the failed one waits');
    for (var i = 0; i < 600 && asked.where((a) => a == '/dead.png').length < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(asked.where((a) => a == '/dead.png').length, 3, reason: 'still tried three times');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });

  testWidgets('a cover that leaves the screen while it downloads ends its download and frees its place at once', (t) async {
    await start(t);
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    final png = img.encodePng(img.Image(width: 2, height: 3));
    final asked = <String>[];
    final held = Completer<void>();
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(r.uri.path);
        r.response.headers.contentType = ContentType('image', 'png');
        if (r.uri.path == '/slow.png') {
          r.response
            ..bufferOutput = false
            ..contentLength = 1 << 20
            ..add(List.filled(4096, 0));
          await r.response.flush();
          await held.future;
        } else {
          r.response.add(png);
        }
        await r.response.close().catchError((_) {});
      });
    });
    addTearDown(() async {
      if (!held.isCompleted) held.complete();
      await server.close(force: true);
    });
    app.covers.setLimit(1);
    Widget cover(String n) => Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(key: ValueKey(n), width: 20, height: 30, child: CoverImage(AppImage.url('http://127.0.0.1:${server.port}/$n.png'))));
    Future<void> until(bool Function() test) async {
      for (var i = 0; i < 300 && !test(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
    }

    await t.pumpWidget(cover('slow'));
    await until(() => asked.isNotEmpty);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pumpWidget(cover('next'));
    await until(() => asked.contains('/next.png'));
    expect(asked, ['/slow.png', '/next.png'], reason: 'the place the slow one held is free once it left');
    await until(() => app.covers.running + app.covers.waiting == 0);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });
}
