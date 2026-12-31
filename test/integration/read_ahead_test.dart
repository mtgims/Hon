// The next chapters of a title being read, saved by Hon itself and deleted once read.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

void main() {
  late Harness h;
  late App a;
  late Gallery garden;

  /// Moonlit Garden, chapters 1 to 6 of 4 pages, in the library.
  Future<void> start({String ahead = '2'}) async {
    h = await Harness.start();
    h.site.more = 3;
    a = await h.open();
    final src = await h.install(a);
    garden = await src.detail((await src.search(SearchQuery(text: 'Moonlit'))).items.single);
    a.shelf.add(garden);
    a.settings
      ..set('dl.format', 'cbz')
      ..set('dl.ahead', ahead);
  }

  Gallery chapter(int n) => garden.chapterOf(garden.chapters[n - 1]);
  List<String> queued() => [for (final t in a.downloads.tasks) t.gallery.chapter];
  List<String> saved() => [for (final k in a.library.byKey.keys) if (k.contains('#')) k.split('#').last]..sort();
  void read(int n) => a.history.record(chapter(n), 3);

  Future<void> fetch(int n) async {
    await a.readAhead.fetch(chapter(n));
    await settled(a.downloads);
    await a.library.scan();
  }

  test('reading a quarter of a chapter, or half a minute, fetches the next ones; a look does not', () async {
    await start();
    a.readAhead.at(chapter(1), 0);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(queued(), isEmpty);
    a.readAhead.at(chapter(1), 1);
    await until(a.downloads, () => a.downloads.tasks.length == 2);
    expect(queued(), ['c2', 'c3']);
    await settled(a.downloads);

    expect(a.readAhead.lookFor, const Duration(seconds: 30));
    a.readAhead
      ..lookFor = const Duration(milliseconds: 100)
      ..at(chapter(3), 0)
      ..closed(garden.seriesKey);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(queued(), ['c2', 'c3'], reason: 'closed before it was reading');
    a.readAhead.at(chapter(3), 0);
    await until(a.downloads, () => a.downloads.tasks.length == 4);
    expect(queued(), ['c2', 'c3', 'c4', 'c5']);
    await settled(a.downloads);
  });

  test('read, they go when the reader closes, and the next ones are ready', () async {
    await start();
    await fetch(1);
    expect(saved(), ['c2', 'c3']);
    read(1);
    read(2);
    a.history.record(chapter(3), 1);
    final d = a.readAhead.closed(garden.seriesKey)!;
    expect([for (final i in d.items) i.gallery.chapter], ['c2'], reason: 'the third is not finished, the first was never fetched');
    await d.now();
    await a.library.rescan();
    expect(saved(), ['c3']);
    expect(h.libraryFiles().where((f) => f.contains('c2')), isEmpty);
    await fetch(3);
    expect(saved(), ['c3', 'c4', 'c5']);
    expect(a.readAhead.closed(garden.seriesKey), isNull);
  });

  test('undone, a chapter stays for good', () async {
    await start();
    await fetch(1);
    read(2);
    expect(a.readAhead.closed(garden.seriesKey)!.undo(), isTrue);
    expect(saved(), ['c2', 'c3']);
    expect(a.readAhead.closed(garden.seriesKey), isNull);
  });

  test("chapters the user saved or asked for are theirs, and one they deleted or cancelled isn't fetched again", () async {
    await start(ahead: '3');
    a.downloads.add(chapter(2));
    await settled(a.downloads);
    await a.library.scan();
    await fetch(1);
    expect(saved(), ['c2', 'c3', 'c4']);
    a.downloads.add(chapter(3)); // saved already: it's to stay
    read(2);
    read(3);
    expect(a.readAhead.closed(garden.seriesKey), isNull);

    await a.deleteFiles([a.library.byKey[chapter(4).key]!]).now();
    await a.library.rescan();
    h.site.holdPages = Completer();
    await a.readAhead.fetch(chapter(3));
    expect([for (final t in a.downloads.tasks) if (t.status.name != 'done') t.gallery.chapter], ['c5', 'c6']);
    a.downloads.cancelUnfinished();
    h.site.holdPages!.complete();
    h.site.holdPages = null;
    await a.readAhead.fetch(chapter(3));
    await settled(a.downloads);
    await a.library.rescan();
    expect(saved(), ['c2', 'c3']);
  });

  test('asked for the whole series, all of it stays', () async {
    await start();
    await fetch(1);
    a.downloads.add(garden);
    await settled(a.downloads);
    await a.library.scan();
    for (var n = 1; n <= 6; n++) {
      read(n);
    }
    expect(a.readAhead.closed(garden.seriesKey), isNull);
  });

  test('off, private, without history or not in the library: nothing is fetched or deleted', () async {
    await start();
    await fetch(1);
    read(2);
    final off = [
      (() => a.settings.set('dl.ahead', 'off'), () => a.settings.set('dl.ahead', '2')),
      (() => a.settings.private = true, () => a.settings.private = false),
      (() => a.settings.set('priv.history', false), () => a.settings.set('priv.history', true)),
    ];
    for (final (turn, back) in off) {
      turn();
      await a.readAhead.fetch(chapter(3));
      expect(a.readAhead.closed(garden.seriesKey), isNull);
      back();
    }
    a.settings.set('dl.aheadDelete', false);
    expect(a.readAhead.closed(garden.seriesKey), isNull);
    a.settings.set('dl.aheadDelete', true);
    a.shelf.remove(garden.seriesKey);
    await a.readAhead.fetch(chapter(3));
    expect(queued(), ['c2', 'c3']);
  });

  test('those already read, and those the filter hides, are passed over', () async {
    await start();
    read(3);
    a.settings.setChapterFilter(garden.seriesKey, const ChapterFilter(read: 'unread'));
    await fetch(1);
    expect(saved(), ['c2', 'c4']);
  });

  test('a title set to never is left alone', () async {
    await start();
    a.settings.pickDownloads(garden.seriesKey, 'never');
    await a.readAhead.fetch(chapter(1));
    expect(queued(), isEmpty);
    a.settings.pickDownloads(garden.seriesKey, null);
    await a.readAhead.fetch(chapter(1));
    expect(queued(), ['c2', 'c3']);
    await settled(a.downloads);
  });

  test('turned off while the site is asked, nothing is queued', () async {
    await start();
    final going = a.readAhead.fetch(chapter(1));
    a.settings.set('dl.ahead', 'off');
    await going;
    expect(queued(), isEmpty);
  });

  test('after a restart they are still known; with the list lost, nothing is deleted', () async {
    await start();
    await fetch(1);
    read(2);
    await h.close(a);
    a = await h.open();
    await a.history.loadSeries(garden.seriesKey);
    expect(a.readAhead.closed(garden.seriesKey)!.undo(), isTrue);
    await h.close(a);
    for (final f in ['ahead.json', 'ahead.json.bak']) {
      final file = File(p.join(h.dir.path, 'data', f));
      if (file.existsSync()) file.deleteSync();
    }
    a = await h.open();
    await a.history.loadSeries(garden.seriesKey);
    expect(a.readAhead.closed(garden.seriesKey), isNull);
    expect(saved(), ['c2', 'c3']);
  });

  test('with the library folder away, nothing is fetched or deleted', () async {
    await start();
    await fetch(1);
    read(2);
    Directory(h.libraryDir).renameSync('${h.libraryDir} gone');
    await a.library.rescan();
    expect(a.library.away, isNotNull);
    expect(a.readAhead.closed(garden.seriesKey), isNull);
    await a.readAhead.fetch(chapter(3));
    expect(queued(), ['c2', 'c3']);
    Directory('${h.libraryDir} gone').renameSync(h.libraryDir);
  });
}
