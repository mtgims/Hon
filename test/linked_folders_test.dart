import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/folder_walk.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/library_index.dart';
import 'package:hon/core/linked_covers.dart';
import 'package:hon/core/linked_folders.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/core/work.dart';
import 'package:image/image.dart' as im;
import 'package:path/path.dart' as p;

import 'support/local_files.dart';

void main() {
  late Directory dir;
  late Db db;
  late Library library;
  late Shelf shelf;
  late LinkedFolders linked;
  String at(String path) => p.joinAll([dir.path, 'drive', ...path.split('/')]);

  Future<void> start({bool cleared = false}) async {
    if (cleared) File(p.join(dir.path, 'index.db')).deleteSync();
    db = await Db.open(p.join(dir.path, 'hon.db'), honSchema);
    library = Library(() => p.join(dir.path, 'Library'));
    shelf = Shelf(db: db);
    await shelf.load();
    linked = LinkedFolders(db, LibraryIndex(p.join(dir.path, 'index.db')), shelf, library, covers: LinkedCovers(Directory(p.join(dir.path, 'covers'))));
    await linked.load();
  }

  Future<void> end() async {
    await linked.close();
    await db.flush();
    await db.close();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-linked');
    Directory(at('')).createSync();
    await start();
  });
  tearDown(() async {
    await end();
    await dir.delete(recursive: true);
  });

  void chapters(String folder, int n, {int from = 1, String? comicInfo}) {
    for (var i = from; i < from + n; i++) {
      cbz(at('$folder/Chapter $i.cbz'), pages: i, comicInfo: comicInfo);
    }
  }

  Future<LinkedFolder> add({Choice Function(LocalWorkLike w)? choose}) async {
    final f = await linked.add(at(''), const []);
    final into = await linked.intake(f, (w) => choose?.call((title: w.title, series: w.series)) ?? (on: true, title: w.title, split: false));
    await walkFolder(f.path, onBranch: into.take, stop: Stop());
    await into.end();
    return f;
  }

  String keyOf(String title) => shelf.entries.values.singleWhere((e) => e.gallery.title == title).key;
  List<String> titles() => [for (final e in shelf.entries.values) e.gallery.title]..sort();
  Future<List<String>> files(String key) async {
    await linked.open(key);
    return [for (final c in library.byKey[key]!.chapters) '${c.gallery.chapter} ${p.relative(c.path, from: at(''))}'];
  }

  test('titles join the library with their files where they are, also after a restart', () async {
    chapters('Rain', 3);
    chapters('Snow', 2);
    images(at('Alone'), 2);
    final before = listing(at(''));
    await add();
    expect(titles(), ['Alone', 'Rain', 'Snow']);
    final rain = keyOf('Rain');
    for (final again in [false, true]) {
      if (again) {
        await end();
        await start();
      }
      expect(library.items, isEmpty, reason: 'nothing of it is in the library folder');
      expect(await files(rain), ['Chapter 1 Rain/Chapter 1.cbz', 'Chapter 2 Rain/Chapter 2.cbz', 'Chapter 3 Rain/Chapter 3.cbz']);
      expect(await library.pages(library.byKey['$rain#Chapter 3']!), hasLength(3));
      expect(await library.pages(library.byKey[keyOf('Alone')]!), hasLength(2));
    }
    expect(listing(at('')), before);
  });

  test('pages are counted once a series was opened', () async {
    chapters('Rain', 3);
    await add();
    final key = keyOf('Rain');
    expect([for (final c in await shelf.chaptersOf(key)) c.pages], [1, 0, 0]);
    await linked.open(key);
    for (var i = 0; i < 100 && (await shelf.chaptersOf(key)).last.pages == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect([for (final c in await shelf.chaptersOf(key)) c.pages], [1, 2, 3]);
    expect([for (final c in await shelf.chaptersOf(key)) c.number], [1, 2, 3]);
  });

  test('new chapters and titles come in, and the chapters are news', () async {
    chapters('Rain', 2);
    final f = await add();
    final rain = keyOf('Rain');
    await files(rain);
    chapters('Rain', 1, from: 3);
    chapters('Fog', 1);
    await linked.check(f);
    expect(titles(), ['Fog', 'Rain']);
    expect([for (final u in shelf.updates) '${u.key} ${u.chapter.id}'], ['$rain Chapter 3']);
    expect(await files(rain), hasLength(3));
  });

  test('a title taken out stays out, and can come back', () async {
    chapters('Rain', 2);
    chapters('Snow', 2);
    final f = await add();
    final rain = keyOf('Rain'), was = shelf.remove(rain)!;
    expect(library.byKey[rain], isNull);
    chapters('Rain', 1, from: 3);
    await linked.check(f);
    await end();
    await start();
    await linked.check(linked.folders.single);
    expect(titles(), ['Snow']);
    shelf.restore(was);
    expect(await files(rain), hasLength(3));
  });

  test('importing the folder again puts back what is ticked', () async {
    chapters('Rain', 2);
    chapters('Snow', 2);
    await add();
    final rain = keyOf('Rain'), snow = keyOf('Snow');
    shelf
      ..remove(rain)
      ..remove(snow);
    await end();
    await start();
    await add(choose: (w) => (on: w.title == 'Rain', title: w.title, split: false));
    expect(shelf.entries.keys, [rain]);
    expect(await files(rain), hasLength(2));
  });

  test('what was unticked, renamed or split goes in so, and stays so', () async {
    chapters('Rain', 2);
    chapters('Snow', 2);
    chapters('Fog', 2);
    final f = await add(choose: (w) => (on: w.title != 'Rain', title: w.title == 'Snow' ? 'My Snow' : w.title, split: w.title == 'Fog'));
    final expected = ['Chapter 1', 'Chapter 2', 'My Snow'];
    expect(titles(), expected);
    for (final x in ['Rain', 'Snow', 'Fog']) {
      chapters(x, 1, from: 3);
    }
    await linked.check(f);
    expect(titles(), ['Chapter 1', 'Chapter 2', 'Chapter 3', 'My Snow']);
    expect(await files(keyOf('My Snow')), hasLength(3));
  });

  group('without the drive', () {
    late LinkedFolder f;
    late String rain;
    final away = <String, Future<void> Function()>{
      'gone': () async => Directory(at('')).renameSync('${at('')}-away'),
      'an empty folder in its place': () async {
        Directory(at('')).renameSync('${at('')}-away');
        Directory(at('')).createSync();
      },
    };
    setUp(() async {
      chapters('Rain', 2);
      chapters('Snow', 1);
      f = await add();
      rain = keyOf('Rain');
    });

    for (final MapEntry(key: how, value: takeOut) in away.entries) {
      test('$how: everything stays, and works again when it is back', () async {
        await takeOut();
        await end();
        await start();
        f = linked.folders.single;
        await linked.check(f);
        expect((f.there, linked.missing(rain)), (false, Missing.folder));
        expect(titles(), ['Rain', 'Snow']);
        expect(library.byKey[rain], isNotNull);
        expect([for (final c in await shelf.chaptersOf(rain)) c.id], ['Chapter 1', 'Chapter 2']);
        if (Directory(at('')).existsSync()) Directory(at('')).deleteSync();
        Directory('${at('')}-away').renameSync(at(''));
        await linked.look();
        await linked.check(f);
        expect(linked.missing(rain), isNull);
        expect(await files(rain), hasLength(2));
      });
    }

    test('a cleared cache is read again, also when the series was opened without the drive first', () async {
      await away['gone']!();
      await end();
      await start(cleared: true);
      await linked.open(rain);
      expect(titles(), ['Rain', 'Snow']);
      Directory('${at('')}-away').renameSync(at(''));
      expect(await files(rain), ['Chapter 1 Rain/Chapter 1.cbz', 'Chapter 2 Rain/Chapter 2.cbz']);
    });

    test('at another place, it is found there with everything it had', () async {
      final to = p.join(dir.path, 'other');
      Directory(at('')).renameSync(to);
      Directory(p.join(dir.path, 'empty')).createSync();
      await expectLater(linked.moved(f, p.join(dir.path, 'empty')), throwsA(isA<UnusableLink>()));
      await linked.moved(f, to);
      await linked.open(rain);
      expect(library.byKey[rain]!.chapters.first.path, p.join(to, 'Rain', 'Chapter 1.cbz'));
      expect(titles(), ['Rain', 'Snow']);
    });
  });

  test('covers are kept small, and shown without the drive', () async {
    Directory(at('Rain')).createSync();
    File(at('Rain/cover.png')).writeAsBytesSync(im.encodePng(im.Image(width: 1200, height: 9000)));
    chapters('Rain', 1);
    images(at('Alone'), 1);
    final f = await add();
    await linked.check(f);
    Directory(at('')).renameSync('${at('')}-away');
    await linked.check(f);
    Future<im.Image> cover(String title) async => im.decodeJpg(await (await library.cover(library.byKey[keyOf(title)]!) as FilePage).file.readAsBytes())!;
    final rain = await cover('Rain'), alone = await cover('Alone');
    expect((rain.width, rain.height), (480, 960));
    expect((alone.width, alone.height), (20, 30));
  });

  test('a title renamed or moved in its folder is the same one', () async {
    chapters('Rain', 3);
    chapters('Snow', 3);
    // The same chapter names, and other sizes.
    cbz(at('Snow/Chapter 1.cbz'), pages: 9);
    cbz(at('Akira.cbz'), pages: 7);
    final f = await add();
    final rain = keyOf('Rain'), akira = keyOf('Akira');
    Directory(at('Read')).createSync();
    Directory(at('Rain')).renameSync(at('Read/Rain (2020)'));
    File(at('Akira.cbz')).renameSync(at('Akira (1988).cbz'));
    await linked.check(f);
    expect(titles(), ['Akira', 'Rain', 'Snow']);
    expect(await files(rain), contains('Chapter 1 Read/Rain (2020)/Chapter 1.cbz'));
    expect(p.basename(library.byKey[akira]!.path), 'Akira (1988).cbz');
    expect([linked.missing(rain), linked.missing(akira)], [null, null]);
  });

  test('a deleted title says so and stays until it is taken out; one that comes back is found', () async {
    chapters('Rain', 2);
    chapters('Snow', 1);
    final f = await add();
    final rain = keyOf('Rain');
    Directory(at('Rain')).renameSync(p.join(dir.path, 'bin'));
    await linked.check(f);
    expect(titles(), ['Rain', 'Snow']);
    expect(linked.missing(rain), Missing.files);
    Directory(p.join(dir.path, 'bin')).renameSync(at('Rain'));
    await linked.check(f);
    expect(linked.missing(rain), isNull);
  });

  test("a folder that can't be read loses none of its titles", () async {
    chapters('Shut/Rain', 2);
    chapters('Snow', 1);
    final f = await add();
    Process.runSync('chmod', ['000', at('Shut')]);
    addTearDown(() => Process.runSync('chmod', ['755', at('Shut')]));
    await linked.check(f);
    expect(linked.missing(keyOf('Rain')), isNull);
  }, skip: Platform.isWindows ? 'no permissions to take away' : false);

  test('the folder added again finds the reading of its titles', () async {
    chapters('Rain', 2);
    final f = await add();
    final rain = keyOf('Rain');
    await linked.forget(f);
    expect([...titles(), ...library.byKey.keys, ...linked.folders], isEmpty);
    await add();
    expect(keyOf('Rain'), rain);
    expect(await files(rain), hasLength(2));
  });

  test("Hon's own downloads keep their ids, and a site's longer list stays", () async {
    Gallery ch(int i) => Gallery(source: 'site', id: 't', title: 'Tale', chapter: 'c$i', chapterTitle: 'Part $i', chapterNumber: i * 1.0, pages: 1);
    for (var i = 1; i <= 3; i++) {
      cbz(at('Tale/$i.cbz'), info: ch(i).encode());
    }
    final f = await add();
    await linked.check(f);
    expect([for (final c in await shelf.chaptersOf('site:t')) c.id], ['c1', 'c2', 'c3']);
    expect(await files('site:t'), ['c1 Tale/1.cbz', 'c2 Tale/2.cbz', 'c3 Tale/3.cbz']);
    await shelf.refresh(shelf.entries['site:t']!.gallery.let((g) => Gallery.fromJson(g.toJson())..chapters = [for (var i = 1; i <= 5; i++) ch(i).asChapter]));
    cbz(at('Tale/4.cbz'), info: ch(4).encode());
    await linked.check(f);
    expect([for (final c in await shelf.chaptersOf('site:t')) c.id], ['c1', 'c2', 'c3', 'c4', 'c5']);
    expect(await files('site:t'), hasLength(4));
  });

  test('nothing in the folder can be deleted or written through the library', () async {
    chapters('Rain', 2);
    await add();
    final before = listing(at('')), key = keyOf('Rain');
    await linked.open(key);
    final it = library.byKey[key]!;
    await library.delete(it);
    await library.delete(it.chapters.first);
    expect(await library.saveArt(it.path, png(1), 'cover.png'), isFalse);
    expect(listing(at('')), before);
  });

  test('a folder in the library, around it, or around a linked one is refused', () async {
    chapters('In/Rain', 1);
    await linked.add(at('In'), const []);
    expect(linked.refusal(p.join(dir.path, 'Library', 'x')), isNotNull);
    expect(linked.refusal(dir.path), isNotNull);
    expect(linked.refusal(at('')), isNotNull);
    expect(linked.refusal(p.join(dir.path, 'else')), isNull);
    expect(linked.refusal(at('In/Rain')), 'Hon already reads that folder');
  });
}

typedef LocalWorkLike = ({String title, bool series});

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
