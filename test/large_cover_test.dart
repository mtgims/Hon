import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/large_covers.dart';
import 'package:hon/core/library_item.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'app_test.dart' show FakeSource;
import 'favorites_test.dart' show start;
import 'support/fake_catalogue.dart';

Uint8List png(int width, [int red = 0]) => img.encodePng(img.fill(img.Image(width: width, height: width * 3 ~/ 2), color: img.ColorRgb8(red, 90, 90)));

/// A site whose pages give [cover], once its extension knows of it.
class CoverSource extends FakeSource {
  CoverSource(this.cover) : super(0);
  String cover;
  final read = <String>[];

  /// Its answers wait for this.
  Future<void>? held;

  @override
  String get id => 'site';

  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    read.add(g.id);
    await held;
    return Gallery.fromJson({...g.toJson(), 'cover': cover});
  }
}

void main() {
  late List<String> asked;
  late String base;
  late Set<String> gone;
  var sharp = '';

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
            ..add(png(r.uri.path == '/large.png' || r.uri.path == sharp ? 600 : 40));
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

  group('a title in the library from before its source gave larger pictures', () {
    Gallery old([String id = '1']) => Gallery(source: 'site', id: id, title: 'One', kind: 'series', thumb: '$base/small.png');

    Future<void> showOld(WidgetTester t, {bool shown = true, bool large = true, String id = '1'}) => t.pumpWidget(MaterialApp(
        home: TickerMode(enabled: shown, child: ListenableBuilder(listenable: app.shelf, builder: (_, _) =>
            Center(child: SizedBox(width: 200, height: 300, child: GalleryCover(app.shelf['site:$id']!.gallery, width: 200, large: large)))))));

    Future<void> wait(WidgetTester t) async {
      await t.pump(const Duration(seconds: 1));
      await settle(t);
    }

    testWidgets('gets one when its cover is drawn large, and not in a list', (t) async {
      await serve(t);
      final src = app.sources['site'] = CoverSource('$base/large.png');
      app.shelf.add(old());
      await showOld(t, large: false);
      await wait(t);
      expect(src.read, isEmpty);
      await showOld(t);
      await wait(t);
      await until(t, () => (width(t) ?? 0) > 40);
      expect(width(t), 256);
      expect(src.read, ['1']);
      await end(t);
    });

    testWidgets('gets one after its extension is updated behind the open Library', (t) async {
      await serve(t);
      final before = app.sources['site'] = CoverSource('');
      app.shelf.add(old());
      await showOld(t);
      await wait(t);
      await showOld(t, shown: false);
      final after = app.sources['site'] = CoverSource('$base/large.png');
      await wait(t);
      expect(after.read, isEmpty, reason: 'nobody sees it');
      await showOld(t);
      await wait(t);
      await until(t, () => (width(t) ?? 0) > 40);
      expect(width(t), 256);
      expect([before.read, after.read], [['1'], ['1']]);
      await end(t);
    });

    testWidgets('a site without larger pictures is asked once, not for each title', (t) async {
      await serve(t);
      final src = app.sources['site'] = CoverSource('');
      for (final id in ['1', '2']) {
        app.shelf.add(old(id));
        await showOld(t, id: id);
        await wait(t);
      }
      await showOld(t, id: '1');
      await wait(t);
      expect(src.read, ['1']);
      await end(t);
    });

    testWidgets('titles of one site shown side by side each get theirs', (t) async {
      await serve(t);
      final answer = Completer<void>();
      final src = app.sources['site'] = CoverSource('$base/large.png')..held = answer.future;
      app.shelf..add(old())..add(old('2'));
      await t.pumpWidget(MaterialApp(home: Row(children: [
        for (final id in ['1', '2']) SizedBox(width: 200, height: 300, child: GalleryCover(old(id), width: 200, large: true)),
      ])));
      await wait(t);
      expect(src.read, ['1'], reason: 'one at a time');
      answer.complete();
      await wait(t);
      expect(src.read, ['1', '2']);
      expect([for (final id in ['1', '2']) app.shelf['site:$id']!.gallery.cover], ['$base/large.png', '$base/large.png']);
      await end(t);
    });

    testWidgets('one only passed by on the way to another is not asked for', (t) async {
      await serve(t);
      final src = app.sources['site'] = CoverSource('$base/large.png');
      app.shelf..add(old())..add(old('2'));
      await showOld(t);
      await t.pump(const Duration(milliseconds: 100));
      await showOld(t, id: '2');
      await wait(t);
      expect(src.read, ['2']);
      await end(t);
    });
  });

  testWidgets('a sharper cover from the catalogue is drawn over the source\'s, which stays when it is gone', (t) async {
    await serve(t);
    App.testCatalogue = (_) => MangaBaka(FakeFetch((_, _) => mbSearch(const [FakeTitle(1, 'One')], 1, 50, base: base)).call, away: false);
    addTearDown(() => App.testCatalogue = (_) => memoryCatalogue());
    final g = title()..cover = '';
    Future<void> showIt() => t.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: 200, height: 300, child: GalleryCover(g, width: 200, large: true)))));
    sharp = '/cover/w960/1.jpg';
    await showIt();
    await until(t, () => width(t) != null);
    expect(width(t), 40);
    await t.pump(const Duration(seconds: 1));
    await until(t, () => (width(t) ?? 0) > 40);
    expect(width(t), 256);
    await t.pumpWidget(const SizedBox());

    gone.add(sharp);
    await t.runAsync(app.images.clear);
    imageCache..clear()..clearLiveImages();
    await showIt();
    await t.pump(const Duration(milliseconds: 500));
    await until(t, () => width(t) != null);
    await settle(t);
    expect(width(t), 40);
    await end(t);
  });

  testWidgets("a title drawn with the catalogue's cover has it in lists too, and never shows the other first", (t) async {
    await serve(t);
    App.testCatalogue = (_) => MangaBaka(FakeFetch((_, _) => mbSearch(const [FakeTitle(1, 'One')], 1, 50, base: base)).call, away: false);
    addTearDown(() => App.testCatalogue = (_) => memoryCatalogue());
    final g = title()..cover = '';
    sharp = '/cover/w960/1.jpg';
    Widget cover({required bool large}) =>
        SizedBox(width: large ? 200 : 60, height: large ? 300 : 90, child: GalleryCover(g, width: large ? 200 : 60, large: large));
    await t.pumpWidget(MaterialApp(home: Center(child: Row(mainAxisSize: MainAxisSize.min, children: [cover(large: true), cover(large: false)]))));
    bool from(String path) => t.widgetList<RawImage>(find.byType(RawImage)).isNotEmpty &&
        t.widgetList<CoverImage>(find.byType(CoverImage)).any((c) => switch (c.image) { BoxImage(image: AppImage(:final key)) => key.endsWith(path), _ => false });
    int sharpOnes() => t.widgetList<CoverImage>(find.byType(CoverImage)).where((c) => switch (c.image) { BoxImage(image: AppImage(:final key)) => key.endsWith(sharp), _ => false }).length;
    await until(t, () => width(t) != null);
    expect(from(sharp), isFalse);
    await t.pump(const Duration(seconds: 1));
    await until(t, () => sharpOnes() == 2);
    expect(sharpOnes(), 2, reason: 'the large one and the small one');

    // Built again, as on scrolling back to it.
    await t.pumpWidget(const SizedBox());
    imageCache..clear()..clearLiveImages();
    await t.pumpWidget(MaterialApp(home: Center(child: cover(large: false))));
    for (var i = 0; i < 40; i++) {
      expect(from('/small.png'), isFalse);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
    expect(from(sharp), isTrue);
    expect(t.widgetList<CoverImage>(find.byType(CoverImage)).map((c) => c.colorKey), everyElement(g.thumb), reason: 'its page finds its colour');

    // Saved, with the site's small one as its cover.
    late Directory dir;
    await t.runAsync(() async => dir = await Directory.systemTemp.createTemp('hon_cover'));
    addTearDown(() => dir.deleteSync(recursive: true));
    final item = LibraryItem(g, dir.path, DateTime(2026), art: File('${dir.path}/cover.png')..writeAsBytesSync(png(40)));
    await t.pumpWidget(const SizedBox());
    imageCache..clear()..clearLiveImages();
    await t.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: 60, height: 90, child: GalleryCover(g, item: item, width: 60)))));
    for (var i = 0; i < 60; i++) {
      expect(width(t), isNot(40));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
    expect(from(sharp), isTrue);

    app.settings.set('detail.largePicture', 'source');
    await t.pump();
    expect(from(sharp), isFalse);
    await end(t);
  });

  testWidgets("a title drawn with its site's larger picture has it in lists too, also after a start", (t) async {
    await serve(t);
    Widget both({required bool large}) => MaterialApp(home: Center(child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (large) SizedBox(width: 200, height: 300, child: GalleryCover(title(), width: 200, large: true)),
          SizedBox(width: 60, height: 90, child: GalleryCover(title(), width: 60)),
        ])));
    int larges() => t.widgetList<CoverImage>(find.byType(CoverImage)).where((c) => switch (c.image) { BoxImage(image: AppImage(:final key)) => key.endsWith('/large.png'), _ => false }).length;
    await t.pumpWidget(both(large: true));
    await until(t, () => larges() == 2);
    expect(larges(), 2);
    expect(asked.where((a) => a == '/large.png'), hasLength(1));
    await end(t);

    final again = LargeCovers(app.images, app.shelf, app.sources);
    expect(again.drawn(title()), isTrue);
    expect(again.drawn(Gallery(source: 'site', id: '2', title: 'Two', thumb: '$base/small.png', cover: '$base/other.png')), isFalse);
  });
}
