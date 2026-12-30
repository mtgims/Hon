// A series' chapters stay in one folder, whatever its site or the folder template call it later.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/sources/source.dart';
import 'package:path/path.dart' as p;

import '../support/fake_site.dart';
import '../support/fake_storage.dart';
import '../support/harness.dart';

const id = FakeSite.extensionId;

void main() {
  late Harness h;
  late App app;
  late Source src;
  late FakeStorage phone;

  setUp(() async {
    h = await Harness.start();
    phone = FakeStorage(await Directory.systemTemp.createTemp('hon_shared'))..isAllowed = true;
    addTearDown(() => phone.dir.delete(recursive: true));
    app = await h.open(storage: phone);
    src = await h.install(app);
    app.settings.set('dl.format', 'cbz');
  });

  Future<Gallery> series() async => src.detail((await src.search(SearchQuery(text: 'garden'))).items.single);
  Future<void> save(int chapter) async {
    final s = await series();
    app.downloads.add(s.chapterOf(s.chapters[chapter - 1]));
    await settled(app.downloads);
    expect(app.downloads.tasks.last.status, DlStatus.done, reason: app.downloads.tasks.last.error);
  }

  List<String> archives(String dir) =>
      [for (final f in Directory(dir).listSync(recursive: true)) if (f.path.endsWith('.cbz')) p.relative(f.path, from: dir)]..sort();

  test('new chapters go beside the others after the site renames the series, and it shows its new name', () async {
    await save(1);
    h.site.renamed['1'] = 'Moonlight Garden';
    await save(2);
    expect(archives(h.libraryDir), ['$id/Moonlit Garden [1]/001 Chapter 1.cbz', '$id/Moonlit Garden [1]/002 Chapter 2.cbz']);
    expect(app.library.items.single.gallery.title, 'Moonlight Garden');
    expect(app.library.items.single.chapters, hasLength(2));
  });

  test('and after the folder template changes, while a new series follows it', () async {
    await save(1);
    app.settings.set('dl.folder', 'Manga/{title}');
    await save(2);
    final other = await src.detail((await src.search(SearchQuery(text: 'Lanterns'))).items.single);
    app.downloads.add(other);
    await settled(app.downloads);
    expect(archives(h.libraryDir), [
      'Manga/Paper Lanterns/001 Chapter 1.cbz',
      '$id/Moonlit Garden [1]/001 Chapter 1.cbz',
      '$id/Moonlit Garden [1]/002 Chapter 2.cbz',
    ]);
  });

  test('one already in two folders goes on in the one with its name now', () async {
    await save(1);
    final old = Directory(p.join(h.libraryDir, id, 'Moonlit Garden [1]')), now = Directory(p.join(h.libraryDir, id, 'Moonlight Garden [1]'))..createSync();
    File(p.join(old.path, 'info.json')).copySync(p.join(now.path, 'info.json'));
    File(p.join(old.path, '001 Chapter 1.cbz')).copySync(p.join(now.path, '001 Chapter 1.cbz'));
    await app.library.scan();
    h.site.renamed['1'] = 'Moonlight Garden';
    await save(2);
    expect(File(p.join(now.path, '002 Chapter 2.cbz')).existsSync(), isTrue);
    expect(archives(old.path), ['001 Chapter 1.cbz']);
  });

  test("a series still in the library's old folder gets its new chapters where the others will come", () async {
    await save(1);
    final home = await phone.home();
    await app.folder.use(home, bring: true);
    h.site.renamed['1'] = 'Moonlight Garden';
    await save(2);
    expect(archives(home), ['$id/Moonlit Garden [1]/002 Chapter 2.cbz']);
    expect(archives(h.libraryDir), ['$id/Moonlit Garden [1]/001 Chapter 1.cbz'], reason: 'the old folder is only read');
  });

  test("a folder that holds another title is never written into", () async {
    app.settings.set('dl.folder', 'All');
    await save(1);
    final other = await src.detail((await src.search(SearchQuery(text: 'Lanterns'))).items.single);
    app.downloads.add(other);
    await settled(app.downloads);
    expect(app.downloads.tasks.last.error, contains('Folder already holds another gallery'));
    expect(archives(h.libraryDir), ['All/001 Chapter 1.cbz']);
  });
}
