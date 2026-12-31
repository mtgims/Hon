// A chapter closed while the site was still being asked for a page, then opened again.
import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

class Slow extends Source {
  final asked = <Completer<Uri>>[];
  @override
  String get id => 'site';
  @override
  String get name => 'Site';
  @override
  bool get signedIn => false;
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) {
    final c = Completer<Uri>();
    asked.add(c);
    return c.future;
  }
  @override
  Future<Uri?> listedPageUrl(Gallery g, int index) async => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final chapter = Gallery(source: 'site', id: 's/1', title: 'T', pages: 1, chapter: '1');

Future<Slow> boot(WidgetTester t) async {
  final src = Slow();
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings.set('theme.motion', 'off');
  app.sources['site'] = src;
  return src;
}

/// The readers open now, each by a number of its own.
Future<void> show(WidgetTester t, List<int> readers) async {
  await t.pumpWidget(MaterialApp(
      home: Stack(children: [for (final r in readers) Positioned.fill(key: ValueKey(r), child: ReaderScreen(chapter))])));
  await settle(t);
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 10));
}

final failure = find.textContaining('Page 1:');

void main() {
  testWidgets('a page that never came is not the place; one that failed is', (t) async {
    final src = await boot(t);
    await show(t, [1]);
    await show(t, []);
    expect(app.history.of(chapter), isNull, reason: 'closed while the site was still being asked');

    await show(t, [2]);
    src.asked.last.completeError(SourceException('Gone', code: 'notFound'));
    for (var i = 0; i < 40 && failure.evaluate().isEmpty; i++) {
      await settle(t);
    }
    expect(failure, findsOneWidget);
    await close(t);
    expect(app.history.of(chapter)?.page, 0);
  });

  testWidgets('opened again after it closed, a page is asked for anew and never shows the load that was left', (t) async {
    final src = await boot(t);
    await show(t, [1]);
    await show(t, []);
    await show(t, [2]);
    expect(src.asked, hasLength(2));
    src.asked.first.complete(Uri.parse('http://127.0.0.1:9/a'));
    await settle(t);
    expect(failure, findsNothing);
    src.asked.last.completeError(SourceException('No such page'));
    await settle(t);
    expect(find.text('Page 1: No such page'), findsOneWidget, reason: 'its own answer');
    await close(t);
  });

  testWidgets('opened again while the reader before is still closing, it keeps the load they share', (t) async {
    final src = await boot(t);
    await show(t, [1]);
    await show(t, [1, 2]);
    await show(t, [2]);
    expect(src.asked, hasLength(1));
    src.asked.single.complete(Uri.parse('http://127.0.0.1:9/a'));
    await settle(t);
    expect(find.textContaining('Stopped'), findsNothing, reason: 'the first reader left, this one is still waiting');
    await close(t);
  });

  testWidgets('Retry asks the site again', (t) async {
    final src = await boot(t);
    await show(t, [1]);
    src.asked.single.completeError(SourceException('No such page'));
    await settle(t);
    await t.tap(find.text('Retry'));
    await settle(t);
    expect(src.asked, hasLength(2));
    expect(failure, findsNothing, reason: 'loading again');
    await close(t);
  });

  testWidgets('a chapter that waits on a check only a person passes offers to open it', (t) async {
    await boot(t);
    var loads = 0;
    await t.pumpWidget(MaterialApp(
        home: ReaderLoading(title: 'T', load: () async {
      if (loads++ == 0) throw SourceException('site.example wants a person', code: 'browserCheck', source: 'site');
      return const Text('the reader');
    })));
    await settle(t);
    expect(find.text('Retry'), findsNothing);
    await t.tap(find.text('Open the check'));
    await settle(t);
    expect(find.text('the reader'), findsOneWidget);
  });
}
