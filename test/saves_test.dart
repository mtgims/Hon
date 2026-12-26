import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:path/path.dart' as p;

// Hon's own files as the user's disk has them: damaged, of the wrong shape, or not writable.

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('hon-saves'));
  final opened = <App>[];
  // Windows deletes no folder with an open file in it.
  tearDown(() async {
    for (final a in opened) {
      await a.history.db.close();
    }
    opened.clear();
    await dir.delete(recursive: true);
  });

  File data(String name) => File(p.join(dir.path, name));
  Future<App> create() async {
    final a = await App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
    opened.add(a);
    return a;
  }
  Future<App> start() async {
    final a = await create();
    await a.broughtIn;
    return a;
  }
  Map<String, Object?> gallery(String id) => Gallery(source: 'site', id: id, title: 'Work $id').toJson();

  test('a history.json Hon can\'t read is set aside when it\'s brought in, and Hon starts', () async {
    data('history.json').writeAsStringSync(jsonEncode([
      {'gallery': gallery('2')},
    ]));
    final a = await start();
    expect((await a.history.everything()), isEmpty);
    expect(dir.listSync().map((f) => p.basename(f.path)), contains(startsWith('history.json.damaged-')));
  });

  test('a download list of the wrong shape is set aside and Hon starts', () async {
    data('downloads.json').writeAsStringSync('{"tasks": []}');
    final a = await start();
    await a.start();
    expect(a.downloads.tasks, isEmpty);
    expect(a.downloads.file!.recovered, isNotNull);
  });

  test('settings of the wrong shape are kept, not saved over with defaults', () async {
    data('settings.json').writeAsStringSync('[1, 2]');
    final a = await start();
    a.settings.set('ui.layout', 'touch');
    await a.flush();
    final kept = a.settings.store!.recovered!.keptAs;
    expect(File(kept).readAsStringSync(), '[1, 2]');
    expect(jsonDecode(data('settings.json').readAsStringSync()), containsPair('ui.layout', 'touch'));
  });

  test('Hon opens before library.json and history.json are brought in, and what is read meanwhile is kept', () async {
    File('test/fixtures/library_before.json').copySync(data('library.json').path);
    File('test/fixtures/history_hard.json').copySync(data('history.json').path);
    var a = await create();
    expect(a.bringingIn.value, isTrue);
    final read = Gallery(source: 'site', id: 'new', title: 'New', pages: 5);
    a.history.record(read, 2);
    await a.broughtIn;
    expect(a.bringingIn.value, isFalse);
    expect(a.shelf.entries.keys, containsAll(['s:dup', 's:lang', 's:nonum']));
    expect((await a.history.everything()).keys, containsAll(['s:dup#1a', 's:lang#s1', 'site:new']));
    expect((await a.history.everything())['site:new']!.page, 2);
    await a.flush();
    await a.history.db.close();

    a = await start();
    expect(a.bringingIn.value, isFalse, reason: 'brought in once');
    expect(a.shelf.entries.keys, containsAll(['s:dup', 's:lang', 's:nonum']));
    expect((await a.history.everything())['site:new']!.page, 2);
    expect((await a.history.everything())['s:dup#1a']!.page, 19);
  });

  test('a damaged hon.db brings the library back from its copy', () async {
    var a = await start();
    a.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
    await a.flush();
    await a.history.db.backupNow();
    a.shelf.add(Gallery(source: 'site', id: '2', title: 'Work 2'));
    await a.flush();
    await a.history.db.close();
    data('hon.db').writeAsStringSync('this is not a database ' * 100);

    a = await start();
    expect(a.shelf.entries.keys, ['site:1']);
    expect(a.history.db.recovered!.copyFrom, isNotNull);
  });

  test('damaged extensions.json falls back the same way, and the installed files stay', () async {
    final ext = Directory(p.join(dir.path, 'extensions'))..createSync();
    File(p.join(ext.path, 'example.site.js')).writeAsStringSync('// code');
    data('extensions.json').writeAsStringSync('{"installed": [');
    final a = await start();
    expect(a.extensions.installed, isEmpty);
    expect(a.extensions.file.recovered, isNotNull);
    expect(File(p.join(ext.path, 'example.site.js')).existsSync(), isTrue);
  });

  test('one file that can\'t be saved doesn\'t keep the others from being saved', () async {
    final a = await start();
    // Its temporary file can't be made: settings alone fail.
    Directory('${data('settings.json').path}.tmp').createSync();
    a.settings.set('ui.layout', 'touch');
    a.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
    a.history.record(Gallery(source: 'site', id: '1', title: 'Work 1'), 2);
    await a.flush();
    expect(a.settings.store!.error, isNotNull);
    expect(a.unsaved, isTrue);
    final again = await start();
    expect(again.shelf.entries.keys, ['site:1']);
    expect((await again.history.everything())['site:1']?.page, 2);

    Directory('${data('settings.json').path}.tmp').deleteSync();
    await a.settings.store!.retry();
    expect(a.unsaved, isFalse);
    expect(jsonDecode(data('settings.json').readAsStringSync()), containsPair('ui.layout', 'touch'));
  });

  test('a file that fails for another reason than the disk doesn\'t keep the others from being saved', () async {
    final a = await start();
    a.settings.store!.schedule(() => {'zoom': double.nan});
    a.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
    await a.flush();
    expect(a.settings.store!.error, isNotNull);
    expect(a.unsaved, isTrue);
    expect((await start()).shelf.entries.keys, ['site:1']);
  });

  test('settings a reset or an import replaced come back, also after a restart and a second mistake', () async {
    var a = await start();
    a.settings
      ..set('theme.mode', 'dark')
      ..set('net.proxy', 'user:pass@host:1');
    final had = a.settings.snapshot();
    await a.earlierSettings.resetAll();
    await a.earlierSettings.import({'theme.mode': 'light', 'nav': ['library', 'settings']});
    expect(a.settings.s('theme.mode'), 'light');
    await a.flush();
    await a.history.db.close();

    a = await start();
    expect(a.earlierSettings.times, hasLength(2));
    await a.earlierSettings.goBack(a.earlierSettings.times.last);
    expect(a.settings.snapshot(), had);
    expect(a.earlierSettings.times, hasLength(2), reason: 'the ones gone back from are kept');
    await a.flush();
  });

  test('settings that can\'t be kept first are not replaced', () async {
    final a = await start();
    a.settings.set('theme.mode', 'dark');
    await a.flush();
    // A folder in the file's place: it can't be written.
    Directory(data('settings-earlier.json').path).createSync();
    await expectLater(a.earlierSettings.resetAll(), throwsA(isA<Exception>()));
    expect(a.settings.s('theme.mode'), 'dark');
    expect(a.earlierSettings.times, isEmpty);
    a.earlierSettings.file.dispose();
  });
}
