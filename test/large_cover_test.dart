import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library_item.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

Uint8List png(int width, [int red = 0]) => img.encodePng(img.fill(img.Image(width: width, height: width * 3 ~/ 2), color: img.ColorRgb8(red, 90, 90)));

void main() {
  late List<String> asked;
  late String base;
  late Set<String> gone;

  Future<void> serve(WidgetTester t) async {
    await start(t);
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    asked = [];
    gone = {};
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(r.uri.path);
        if (gone.contains(r.uri.path)) {
          r.response.statusCode = 404;
        } else {
          r.response
            ..headers.contentType = ContentType('image', 'png')
            ..add(png(r.uri.path == '/large.png' ? 600 : 40));
        }
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    base = 'http://127.0.0.1:${server.port}';
  }

  Gallery title() => Gallery(source: 'site', id: '1', title: 'One', kind: 'series', thumb: '$base/small.png', cover: '$base/large.png');

  Future<void> show(WidgetTester t, {bool large = true, LibraryItem? item}) => t.pumpWidget(MaterialApp(
      home: Center(child: SizedBox(width: 200, height: 300, child: GalleryCover(title(), item: item, width: 200, large: large)))));

  int? width(WidgetTester t) => t.widgetList<RawImage>(find.byType(RawImage)).map((r) => r.image?.width).nonNulls.lastOrNull;

  Future<void> until(WidgetTester t, bool Function() test) async {
    for (var i = 0; i < 300 && !test(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
  }

  /// Long enough for anything still on its way to be drawn.
  Future<void> settle(WidgetTester t) async {
    var n = 0;
    await until(t, () => n++ > 40);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  }

  testWidgets('a cover in a list never asks for the large picture', (t) async {
    await serve(t);
    await show(t, large: false);
    await until(t, () => width(t) != null);
    await settle(t);
    expect(asked, ['/small.png']);
    expect(width(t), 40);
    await end(t);
  });

  testWidgets('a large cover ends up with the large picture', (t) async {
    await serve(t);
    await show(t);
    await until(t, () => (width(t) ?? 0) > 40);
    expect(width(t), 256, reason: "decoded for its 200 px box, in steps of 64");
    await end(t);
  });

  testWidgets("the small picture stays when the large one can't be had", (t) async {
    await serve(t);
    gone.add('/large.png');
    await show(t);
    await until(t, () => asked.contains('/large.png') && width(t) != null);
    await settle(t);
    expect(width(t), 40);
    await end(t);
  });

  testWidgets("a saved title shows the large picture over the site's small one, never over a cover the user put there", (t) async {
    await serve(t);
    late Directory dir;
    await t.runAsync(() async => dir = await Directory.systemTemp.createTemp('hon_cover'));
    addTearDown(() => dir.deleteSync(recursive: true));
    final art = File('${dir.path}/cover.png');
    final item = LibraryItem(title(), dir.path, DateTime(2026), art: art);

    art.writeAsBytesSync(png(40, 200));
    await show(t, item: item);
    await until(t, () => width(t) != null && asked.contains('/small.png'));
    await settle(t);
    expect(width(t), 40);
    expect(asked, isNot(contains('/large.png')));
    await t.pumpWidget(const SizedBox());

    art
      ..writeAsBytesSync(png(40))
      ..setLastModifiedSync(DateTime(2026, 2));
    await show(t, item: item);
    await until(t, () => (width(t) ?? 0) > 40);
    expect(width(t), 256, reason: "decoded for its 200 px box, in steps of 64");
    expect(art.readAsBytesSync(), png(40), reason: "the user's folder is left as it is");
    await end(t);
  });
}
