import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/folder_walk.dart';
import 'package:hon/core/local_works.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('hon-walk'));
  tearDown(() => dir.delete(recursive: true));
  String at(String path) => p.joinAll([dir.path, ...path.split('/')]);

  Future<List<Branch>> walk({Map<String, String> was = const {}}) async {
    final out = <Branch>[];
    await walkFolder(dir.path, was: (f) => was[f], onBranch: (b) async => out.add(b), stop: Stop());
    return out;
  }

  // What a title is, whatever order it was found in.
  Set<String> shape(Iterable<LocalWork> works) =>
      {for (final w in works) '${w.series ? 'series' : 'title'} ${w.title}: ${[for (final (i, x) in w.parts.indexed) '${p.relative(x.path, from: dir.path)}=${w.series ? w.chapters[i].number : ''}'].join(', ')}'};

  Future<void> same() async {
    final import = findWorksSync([dir.path]).works, here = [for (final b in await walk()) ...b.works];
    expect(shape(here), shape(import));
    expect(here.every((w) => w.parts.first.opened), isTrue);
  }

  void chapters(String folder, int n, {String name = 'Chapter', String? comicInfo}) {
    for (var i = 1; i <= n; i++) {
      cbz(at('$folder/$name $i.cbz'), comicInfo: comicInfo);
    }
  }

  test('titles are the same as Import finds, in every layout', () async {
    for (var i = 0; i < 7; i++) {
      chapters('Series $i x', 3);
    }
    chapters('By author/Ann/Rain', 2);
    chapters('By author/Ann/Snow', 2);
    images(at('By author/Bob/Hail/Chapter 1'), 2);
    images(at('By author/Bob/Hail/Chapter 2'), 2);
    images(at('Alone'), 3);
    for (var v = 1; v <= 6; v++) {
      chapters('Saga/Volume $v', 2);
    }
    for (final t in ['Akira', 'Domu', 'Memories']) {
      cbz(at('Shorts/$t.cbz'));
    }
    chapters('Mixed', 3, name: 'Fog');
    chapters('Mixed', 2, name: 'Mist');
    chapters('Tagged', 3, name: 'x', comicInfo: '<ComicInfo><Series>Real Name</Series></ComicInfo>');
    images(at('Covered'), 0);
    chapters('Covered', 2);
    File(at('Covered/cover.png')).writeAsBytesSync(png(1));
    await same();
  });

  test('volumes and loose chapters right in the folder are one series', () async {
    for (var v = 1; v <= 6; v++) {
      images(at('Vol $v/Chapter $v'), 1);
    }
    await same();
    expect((await walk()).single.works.single.parts, hasLength(6));
  });

  test('folders of pages beside many titles are chapters of one series', () async {
    for (var i = 1; i <= 6; i++) {
      images(at('Chapter $i'), 1);
    }
    chapters('Another/Book', 2);
    await same();
  });

  test('only the first archive of a series is opened', () async {
    chapters('Rain', 40);
    final w = (await walk()).single.works.single;
    expect([for (final x in w.parts) if (x.opened) x.name], ['Chapter 1']);
    expect(w.chapters.last.number, 40);
  });

  test("of Hon's own downloads the first says the series, and the rest are left to be read", () async {
    for (var i = 1; i <= 30; i++) {
      cbz(at('Tale/$i.cbz'), info: Gallery(source: 'site', id: 't', title: 'Tale', chapter: 'c$i', chapterTitle: '', chapterNumber: i * 1.0).encode());
    }
    for (final t in ['One 1', 'One 2']) {
      cbz(at('Galleries/$t.cbz'), info: Gallery(source: 'site', id: t, title: t).encode());
    }
    final works = [for (final b in await walk()) ...b.works]..sort((a, b) => b.parts.length - a.parts.length);
    expect((works.first.hon!.key, works.first.parts.length, works.first.told), ('site:t', 30, false));
    expect(works.first.parts.where((x) => x.opened), hasLength(1));
    expect([for (final w in works.skip(1)) w.parts.single.hon!.key], unorderedEquals(['site:One 1', 'site:One 2']));
  });

  test('a folder that is as it was is not read again, and one with a new chapter is', () async {
    for (var i = 0; i < 6; i++) {
      chapters('Series $i x', 2);
    }
    final first = await walk(), was = {for (final b in first) if (b.path != dir.path) b.path: b.digest};
    expect(was, hasLength(6));
    expect(was.values, everyElement(isNotEmpty));
    cbz(at('Series 3 x/Chapter 3.cbz'));
    final again = await walk(was: was);
    expect([for (final b in again) if (!b.same) ...b.works.map((w) => w.title)], ['Series 3 x']);
    expect([for (final b in again) if (b.same) p.basename(b.path)], hasLength(5));
  });

  test("a folder that can't be listed is told, and has no digest", () async {
    chapters('Shut/In', 1);
    chapters('Open', 1);
    Process.runSync('chmod', ['000', at('Shut/In')]);
    addTearDown(() => Process.runSync('chmod', ['755', at('Shut/In')]));
    final found = await walk();
    expect([for (final b in found) ...b.unread], [at('Shut/In')]);
    expect(found.where((b) => b.unread.isNotEmpty).single.digest, '');
  }, skip: Platform.isWindows ? 'no permissions to take away' : false);

  test('a drive that stops answering ends the walk', () async {
    // A pipe nobody writes to: opening it waits for good.
    final pipe = at('Tale/Chapter 1.cbz');
    Directory(at('Tale')).createSync();
    expect((await Process.run('mkfifo', [pipe])).exitCode, 0);
    addTearDown(() => Process.run('sh', ['-c', ': > "\$1"', 'sh', pipe]).timeout(const Duration(seconds: 5)));
    await expectLater(walkFolder(dir.path, onBranch: (_) async {}, stop: Stop(), silence: const Duration(milliseconds: 300)), throwsA(isA<FolderSilent>()));
  }, skip: Platform.isWindows ? 'no named pipes' : false);

  test('stopping before the readers are there ends it too', () async {
    chapters('Rain', 1);
    for (final wait in [0, 1, 3, 6]) {
      final stop = Stop();
      final run = walkFolder(dir.path, onBranch: (_) async {}, stop: stop);
      var stopped = false;
      final ended = run.then((_) {}, onError: (Object e) {
        stopped = e is Stopped;
      });
      await Future<void>.delayed(Duration(milliseconds: wait));
      stop.stop();
      await ended;
      // One this small may be over by then.
      if (wait == 0) expect(stopped, isTrue);
    }
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('stopping ends it at once', () async {
    for (var i = 0; i < 200; i++) {
      chapters('Series $i x', 1);
    }
    final stop = Stop();
    var n = 0;
    await expectLater(
        walkFolder(dir.path, onBranch: (b) async {
          if (++n == 3) stop.stop();
        }, stop: stop),
        throwsA(isA<Stopped>()));
    final then = n;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(n, then);
  });
}
