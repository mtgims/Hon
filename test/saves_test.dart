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
  tearDown(() => dir.delete(recursive: true));

  File data(String name) => File(p.join(dir.path, name));
  Future<App> start() => App.create(dataDir: dir.path, libraryDir: p.join(dir.path, 'lib'), secrets: Secrets(null));
  Map<String, Object?> gallery(String id) => Gallery(source: 'site', id: id, title: 'Work $id').toJson();

  test('a history entry Hon can\'t read no longer keeps it from starting, and the last good copy comes back', () async {
    data('history.json').writeAsStringSync(jsonEncode([
      {'gallery': gallery('1'), 'page': 3, 'at': '2026-12-01T10:00:00.000'},
    ]));
    var a = await start();
    expect(a.history.entries, hasLength(1));
    a.history.file.schedule(() => [
          {'gallery': gallery('1'), 'page': 4, 'at': '2026-12-01T10:00:00.000'},
        ]);
    await a.flush();
    data('history.json').writeAsStringSync(jsonEncode([
      {'gallery': gallery('2')},
    ]));

    a = await start();
    expect(a.history.entries.values.single.page, 3, reason: 'from the copy made before the last run wrote');
    expect(a.history.file.recovered!.copyFrom, isNotNull);
    expect(File(a.history.file.recovered!.keptAs).readAsStringSync(), contains('"2"'));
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

  test('a damaged library comes back from the last good copy', () async {
    var a = await start();
    a.shelf.add(Gallery(source: 'site', id: '1', title: 'Work 1'));
    await a.flush();
    a = await start();
    a.shelf.add(Gallery(source: 'site', id: '2', title: 'Work 2'));
    await a.flush();
    expect(data('library.json.bak').existsSync(), isTrue);
    data('library.json').writeAsStringSync('{"entries": [');

    a = await start();
    expect(a.shelf.entries.keys, ['site:1']);
    expect(a.shelf.file!.recovered!.copyFrom, isNotNull);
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
    a.history.file.schedule(() => [
          {'gallery': gallery('1'), 'page': 2, 'at': '2026-12-01T10:00:00.000'},
        ]);
    await a.flush();
    expect(a.settings.store!.error, isNotNull);
    expect(a.unsaved, isTrue);
    expect(data('library.json').readAsStringSync(), contains('site'));
    expect(data('history.json').readAsStringSync(), contains('"page":2'));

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
    expect(data('library.json').readAsStringSync(), contains('site'));
  });
}
