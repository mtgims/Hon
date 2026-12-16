// Read opens the reader at once while a slow site answers, once however often it's pressed.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';

class SlowSource extends Source {
  var details = 0, chapters = 0;
  var detailDone = Completer<void>(), chapterDone = Completer<void>();
  Object? chapterError;
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  bool isFavorite(Gallery g) => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    details++;
    await detailDone.future;
    return Gallery(
        source: 'site', id: g.id, title: g.title, kind: 'series',
        chapters: [for (var i = 1; i <= 3; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4)]);
  }

  @override
  Future<Gallery> chapter(Gallery series, String id) async {
    chapters++;
    await chapterDone.future;
    final e = chapterError;
    if (e != null) throw e;
    return Gallery(source: 'site', id: '${series.id}/$id', title: series.title, pages: 4, chapter: id);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<SlowSource> boot(WidgetTester t) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('theme.animations', false);
  final src = app.sources['site'] = SlowSource();
  // As from a card: the series, its chapters not known yet.
  await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'site', id: 's', title: 'Slow series', kind: 'series'))));
  await t.pump();
  return src;
}

Future<void> tapAway(WidgetTester t, Finder f, int times) async {
  for (var i = 0; i < times; i++) {
    final hit = f.hitTestable();
    if (hit.evaluate().isNotEmpty) await t.tap(hit.first, warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('Read while the series loads opens the reader at once, and only once', (t) async {
    final src = await boot(t);
    await t.tap(find.ancestor(of: find.byType(ReadLabel), matching: find.byType(FilledButton)).hitTestable().first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byType(ReaderLoading), findsOneWidget);
    expect(find.descendant(of: find.byType(ReaderLoading), matching: find.byType(CircularProgressIndicator)), findsOneWidget);
    // The page under it can't be pressed again.
    await tapAway(t, find.ancestor(of: find.byType(ReadLabel), matching: find.byType(FilledButton)), 10);
    expect(find.byType(ReaderLoading), findsOneWidget);
    expect(src.details, 1); // the page's fetch and Read's are one
    src.detailDone.complete();
    await t.pump();
    await t.pump();
    expect(src.chapters, 1);
    src.chapterDone.complete();
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReaderScreen, skipOffstage: false), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a chapter that fails to load says so in the reader, and Retry opens it', (t) async {
    final src = await boot(t);
    src
      ..detailDone.complete()
      ..chapterError = SourceException('Site is down');
    await t.pump();
    await t.pump();
    src.chapterDone.complete();
    await t.tap(find.ancestor(of: find.byType(ReadLabel), matching: find.byType(FilledButton)).hitTestable().first);
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Site is down'), findsOneWidget);
    src.chapterError = null;
    await t.tap(find.text('Retry'));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(src.chapters, 2);
    expect(find.byType(ReaderScreen, skipOffstage: false), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}
