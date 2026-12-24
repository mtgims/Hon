import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _json = '''
{"source": "site", "id": "s", "title": "Series", "kind": "series", "chapters": [
  {"id": "1", "title": "One", "number": 1.0, "language": "en", "groups": ["Scans", "Friends"]},
  {"id": "2", "title": "Two", "number": 2.0, "language": "en", "groups": ["Scans", "Friends"]},
  {"id": "3", "title": "Three", "number": 3.0, "language": "es", "groups": ["Scans"]},
  {"id": "4", "title": "Four", "number": 4.0}
]}''';

void expectShared(List<Chapter> c) {
  expect([for (final x in c) (x.id, x.language, x.groups.join('|'))], [('1', 'en', 'Scans|Friends'), ('2', 'en', 'Scans|Friends'), ('3', 'es', 'Scans'), ('4', '', '')]);
  expect(identical(c[0].groups, c[1].groups), isTrue);
  expect(identical(c[0].language, c[1].language), isTrue);
}

void main() {
  test('a downloaded series\' chapters hold one copy of the groups and language they share, after the scan', () async {
    final dir = Directory.systemTemp.createTempSync('hon-repeats');
    addTearDown(() => dir.deleteSync(recursive: true));
    final chapter = Directory(p.join(dir.path, 'Series', 'One'))..createSync(recursive: true);
    File(p.join(chapter.path, '1.png')).writeAsBytesSync([0]);
    File(p.join(dir.path, 'Series', 'info.json')).writeAsStringSync(_json);
    final library = Library(() => dir.path);
    await library.scan();
    expectShared(library.items.single.gallery.chapters);
  });

  test('so do chapters read from hon.db', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    honSchema.create.forEach(db.execute);
    runOps(db, chapterOps('site:s', [
      for (final j in (jsonDecode(_json) as Map)['chapters'] as List) Chapter.fromJson(j)!,
    ]));
    expectShared(readChapters(db, 'site:s'));
  });
}
