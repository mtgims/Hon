// Titles the user deletes leave the library at once, and their files when the time to undo is over.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/sources/source.dart';

import '../support/harness.dart';
import '../support/local_files.dart';

void main() {
  late Harness h;
  late App app;
  late Source src;
  late Gallery garden, lanterns;

  setUp(() async {
    h = await Harness.start();
    app = await h.open();
    src = await h.install(app);
    app.settings.set('dl.format', 'cbz');
    garden = await src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);
    lanterns = (await src.search(SearchQuery(text: 'Lanterns'))).items.single;
    app.downloads
      ..add(garden.chapterOf(garden.chapters[0]))
      ..add(garden.chapterOf(garden.chapters[1]))
      ..add(lanterns);
    await settled(app.downloads);
    await app.library.scan();
  });

  LibraryItem title(String t) => app.library.items.singleWhere((i) => i.gallery.title == t);
  List<String> titles() => [for (final i in app.library.items) i.gallery.title]..sort();
  List<String> chapters() => [for (final c in title('Moonlit Garden').chapters) c.gallery.chapter];

  test('undone, everything is as it was, and no file was touched', () async {
    final files = listing(h.libraryDir), series = title('Moonlit Garden'), keys = app.library.byKey.keys.toSet();
    final d = app.deleteFiles([series, title('Paper Lanterns')]);
    expect([titles(), app.library.byKey.isEmpty], [<String>[], true]);
    expect(listing(h.libraryDir), files);
    expect(d.undo(), isTrue);
    expect(titles(), ['Moonlit Garden', 'Paper Lanterns']);
    expect(app.library.byKey.keys.toSet(), keys);
    expect(identical(title('Moonlit Garden'), series), isTrue);
    expect(await d.done, isEmpty);
    expect(listing(h.libraryDir), files);
  });

  test('deleted, it stays out through every scan, before and after its files go', () async {
    final d = app.deleteFiles([title('Moonlit Garden').chapters.first, title('Paper Lanterns')]);
    await app.library.scan();
    expect([titles(), chapters()], [['Moonlit Garden'], ['c2']]);
    app.downloads.add(garden.chapterOf(garden.chapters[2]));
    await settled(app.downloads);
    await app.library.rescan();
    expect([titles(), chapters()], [['Moonlit Garden'], ['c2', 'c3']]);
    expect(h.libraryFiles().where((f) => f.contains('Lanterns')), isNotEmpty, reason: 'another chapter ends nothing');
    expect(await d.now(), isEmpty);
    await app.library.rescan();
    expect([titles(), chapters()], [['Moonlit Garden'], ['c2', 'c3']]);
    expect(h.libraryFiles().where((f) => f.contains('Lanterns')), isEmpty);
    expect(d.undo(), isFalse);
  });

  test('downloaded again meanwhile, the old files go first and the new ones stay', () async {
    final old = title('Paper Lanterns').path, date = DateTime(2020);
    File page() => Directory(old).listSync().whereType<File>().firstWhere((f) => f.path.contains('1.'));
    page().setLastModifiedSync(date);
    final d = app.deleteFiles([title('Paper Lanterns')]);
    app.downloads.add(lanterns);
    await settled(app.downloads);
    expect(await d.done, isEmpty);
    expect([titles(), title('Paper Lanterns').path], [['Moonlit Garden', 'Paper Lanterns'], old]);
    expect(page().lastModifiedSync().isAfter(date), isTrue);
    expect(d.undo(), isFalse);
  });

  test('a chapter for a series whose saved chapters are all being deleted keeps its details', () async {
    final d = app.deleteFiles(title('Moonlit Garden').chapters.toList());
    expect(titles(), ['Paper Lanterns']);
    app.downloads.add(garden.chapterOf(garden.chapters[2]));
    await settled(app.downloads);
    await d.done;
    await app.library.rescan();
    expect(chapters(), ['c3']);
  });

  test("before the library's folder changes, the files go from the old one", () async {
    final old = title('Paper Lanterns').path, to = '${h.dir.path}/Elsewhere';
    app.deleteFiles([title('Paper Lanterns')]);
    await app.folder.use(to, bring: true);
    expect(Directory(old).existsSync(), isFalse);
    expect(titles(), ['Moonlit Garden']);
  });

  test('leaving Hon deletes at once', () async {
    final old = title('Paper Lanterns').path;
    app.deleteFiles([title('Paper Lanterns')]);
    await app.leave();
    expect(Directory(old).existsSync(), isFalse);
  });

  test('when Hon ends without a warning, the files are still there', () async {
    app.deleteFiles([title('Paper Lanterns')]);
    await h.close(app);
    app = await h.open();
    await app.library.known();
    expect(titles(), ['Moonlit Garden', 'Paper Lanterns']);
  });

  test('another deletion ends the wait of the one before', () async {
    final first = title('Paper Lanterns').path, second = title('Moonlit Garden').path;
    final a = app.deleteFiles([title('Paper Lanterns')]), b = app.deleteFiles([title('Moonlit Garden')]);
    expect(await a.done, isEmpty);
    expect((Directory(first).existsSync(), Directory(second).existsSync()), (false, true));
    expect(b.undo(), isTrue);
    expect(titles(), ['Moonlit Garden']);
  });

  test('what cannot be deleted is in the library again, with the reason', () async {
    final it = title('Paper Lanterns'), folder = it.path;
    await Process.run('chmod', ['555', folder]);
    addTearDown(() => Process.run('chmod', ['755', folder]));
    final failed = await app.deleteFiles([it, title('Moonlit Garden').chapters.first]).now();
    expect([for (final (i, e) in failed) (i.gallery.title, e is FileSystemException)], [('Paper Lanterns', true)]);
    expect([titles(), chapters()], [['Moonlit Garden', 'Paper Lanterns'], ['c2']]);
  }, skip: Platform.isWindows ? 'no chmod' : false);

  test("the user's own comic leaves the library and comes back with its categories", () async {
    cbz('${h.dir.path}/mine/Akira.cbz');
    await app.localImport.start(await app.localImport.look((paths: ['${h.dir.path}/mine/Akira.cbz'], skipped: const [])));
    final own = title('Akira').gallery.key, c = app.shelf.addCategory('Best');
    app.shelf.setCategories([own], [c.id]);
    final d = app.deleteFiles([title('Akira')]);
    expect(app.shelf[own], isNull);
    d.undo();
    expect(app.shelf[own]?.categories, [c.id]);
    await app.deleteFiles([title('Akira')]).now();
    expect(app.shelf[own], isNull);
  });

  test('only what is off the disk counts as deleted', () async {
    app.sources['fav'] = _Favorites(src);
    addTearDown(() => app.sources.remove('fav'));
    final g = Gallery(source: 'fav', id: '1', title: 'Liked', pages: 1);
    cbz('${h.libraryDir}/Liked.cbz', info: g.encode());
    await app.library.scan();
    app.deleteFiles([title('Liked')]).undo();
    expect(app.shelf.deleted, isEmpty);
    await app.deleteFiles([title('Liked')]).now();
    expect(app.shelf.deleted, {'fav:1'});
  });
}

class _Favorites extends Fake implements Source {
  _Favorites(this._of);
  final Source _of;
  @override
  bool get hasFavorites => true;
  @override
  dynamic noSuchMethod(Invocation i) => Function.apply((_of as dynamic).noSuchMethod, [i]);
}
