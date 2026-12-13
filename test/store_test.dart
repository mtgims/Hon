import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/store.dart';
import 'package:path/path.dart' as p;

Map<String, dynamic> object(Object? j) => j is Map<String, dynamic> ? j : throw const FormatException('Not an object');

/// The data folder made read-only (or writable again).
Future<void> readOnly(Directory d, bool on) async => (await Process.run('chmod', [on ? '555' : '755', d.path])).exitCode;

void main() {
  late Directory dir;
  late String path;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-store');
    path = p.join(dir.path, 'data.json');
  });
  tearDown(() async {
    await readOnly(dir, false);
    await dir.delete(recursive: true);
  });

  List<String> names() => [for (final f in dir.listSync()) p.basename(f.path)]..sort();

  test('big files written a piece at a time are byte for byte what one encode gives', () async {
    // Parts and text long enough to cross many chunk edges, with letters of every UTF-8 length and
    // emoji whose surrogate pairs land on the edges.
    final piece = 'aé€😀"\\\n' * 9363;
    final data = {'name': 'Ünïcødé 😀', 'items': [for (var i = 0; i < 40; i++) {'i': i, 'text': piece}]};
    final parts = ['{"items":[', for (var i = 0; i < 40; i++) ...[if (i > 0) ',', jsonEncode({'i': i, 'text': piece})], ']}'];
    final text = jsonEncode(data);
    expect(text.length, greaterThan(1 << 20));
    for (final (what, file, value) in [
      ('plain data', JsonFile(path, away: true), data as Object),
      ('parts', JsonFile(path), RawJson.parts(parts)),
      ('text', JsonFile(path), RawJson(text)),
    ]) {
      file.schedule(() => value);
      await file.flush();
      final expected = switch (value) { RawJson(:final parts?) => parts.join(), RawJson(:final text) => text, _ => jsonEncode(value) };
      expect(File(path).readAsBytesSync(), utf8.encode(expected), reason: what);
    }
  });

  test('a missing file reads as nothing and says nothing', () async {
    final f = JsonFile(path);
    expect(await f.readAs(object), isNull);
    expect(f.recovered, isNull);
    expect(f.unreadable, isNull);
  });

  test('a damaged file is moved aside with the time, and with no copy the store starts empty', () async {
    File(path).writeAsStringSync('{"a": 1');
    final f = JsonFile(path);
    expect(await f.readAs(object), isNull);
    expect(f.recovered!.copyFrom, isNull);
    expect(p.basename(f.recovered!.keptAs), startsWith('data.json.damaged-'));
    expect(File(f.recovered!.keptAs).readAsStringSync(), '{"a": 1');
    expect(File(path).existsSync(), isFalse);
  });

  test('JSON of the wrong shape counts as damaged, not as an empty store', () async {
    File(path).writeAsStringSync('[1, 2]');
    final f = JsonFile(path);
    expect(await f.readAs(object), isNull);
    expect(File(f.recovered!.keptAs).readAsStringSync(), '[1, 2]');
  });

  test('a big damaged file is found on the other isolate too', () async {
    File(path).writeAsStringSync('{"a": [${'1,' * (1 << 20)}');
    final f = JsonFile(path);
    expect(await f.readAs(object), isNull);
    expect(f.recovered, isNotNull);
  });

  test('a second damaged file gets its own name and the first is kept', () async {
    File(path).writeAsStringSync('first');
    final a = JsonFile(path);
    await a.readAs(object);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    File(path).writeAsStringSync('second');
    final b = JsonFile(path);
    await b.readAs(object);
    expect(a.recovered!.keptAs, isNot(b.recovered!.keptAs));
    expect(File(a.recovered!.keptAs).readAsStringSync(), 'first');
    expect(File(b.recovered!.keptAs).readAsStringSync(), 'second');
  });

  test('a good file is copied to .bak once, before the first write of a run', () async {
    File(path).writeAsStringSync('{"v": 1}');
    final f = JsonFile(path);
    expect(await f.readAs(object), {'v': 1});
    expect(File('$path.bak').existsSync(), isFalse, reason: 'nothing written yet');
    f.schedule(() => {'v': 2});
    await f.flush();
    expect(jsonDecode(File('$path.bak').readAsStringSync()), {'v': 1});
    f.schedule(() => {'v': 3});
    await f.flush();
    expect(jsonDecode(File('$path.bak').readAsStringSync()), {'v': 1}, reason: 'the copy is from the start of the run');
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 3});
    expect(f.savedAt, isNotNull);
  });

  test('a damaged file is replaced by its .bak, and a damaged .bak is not used', () async {
    File(path).writeAsStringSync('{"v": 1}');
    final first = JsonFile(path);
    await first.readAs(object);
    first.schedule(() => {'v': 2});
    await first.flush();
    File(path).writeAsStringSync('{"v": 2');

    final f = JsonFile(path);
    expect(await f.readAs(object), {'v': 1});
    expect(f.recovered!.copyFrom, isNotNull);
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 1}, reason: 'the copy is put in place for later reads');
    f.schedule(() => {'v': 5});
    await f.flush();
    expect(jsonDecode(File('$path.bak').readAsStringSync()), {'v': 1});

    File(path).writeAsStringSync('nope');
    File('$path.bak').writeAsStringSync('nor this');
    final g = JsonFile(path);
    expect(await g.readAs(object), isNull);
    expect(g.recovered!.copyFrom, isNull);
  });

  test('nothing damaged or missing is ever copied to .bak', () async {
    File('$path.bak').writeAsStringSync('{"good": true}');
    File(path).writeAsStringSync('{bad');
    final f = JsonFile(path);
    expect(await f.readAs(object), {'good': true});
    f.schedule(() => {'new': 1});
    await f.flush();
    expect(jsonDecode(File('$path.bak').readAsStringSync()), {'good': true});

    final other = p.join(dir.path, 'other.json');
    final g = JsonFile(other);
    expect(await g.readAs(object), isNull);
    g.schedule(() => {'x': 1});
    await g.flush();
    expect(File('$other.bak').existsSync(), isFalse);
  });

  test('a file that can\'t be opened is left as it is and never saved over', () async {
    File(path).writeAsStringSync('{"v": 1}');
    await Process.run('chmod', ['000', path]);
    final f = JsonFile(path);
    expect(await f.readAs(object), isNull);
    expect(f.unreadable, "Hon isn't allowed to read it");
    f.schedule(() => {'v': 2});
    await f.flush();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await Process.run('chmod', ['644', path]);
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 1});
    expect(f.unsaved, isTrue);
    expect(names(), ['data.json']);
  }, skip: Platform.isWindows ? 'chmod' : null);

  test('a failed write says why, keeps what it had to write, leaves no .tmp, and works once it can', () async {
    final f = JsonFile(path);
    await f.readAs(object);
    await readOnly(dir, true);
    f.schedule(() => {'v': 1});
    await expectLater(f.flush(), throwsA(isA<FileSystemException>()));
    expect(f.error, "Hon isn't allowed to write there");
    expect(f.unsaved, isTrue);
    expect(f.savedAt, isNull);
    await readOnly(dir, false);
    expect(names(), isEmpty, reason: 'no .tmp left behind');

    await f.retry();
    expect(f.error, isNull);
    expect(f.unsaved, isFalse);
    expect(f.savedAt, isNotNull);
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 1});
  }, skip: Platform.isWindows ? 'chmod' : null);

  test('a later save doesn\'t hide an earlier failure, and the newest data is what gets written', () async {
    final f = JsonFile(path);
    await readOnly(dir, true);
    f.schedule(() => {'v': 1});
    await expectLater(f.flush(), throwsA(isA<FileSystemException>()));
    f.schedule(() => {'v': 2});
    await expectLater(f.flush(), throwsA(isA<FileSystemException>()));
    expect(f.error, isNotNull);
    await readOnly(dir, false);
    await f.retry();
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 2});
  }, skip: Platform.isWindows ? 'chmod' : null);

  test('a save from the timer that fails raises nothing unhandled, and tries again by itself', () async {
    final unhandled = <Object>[];
    final f = JsonFile(path, retryAfter: const [Duration(milliseconds: 200)]);
    var told = 0;
    f.addListener(() => told++);
    await readOnly(dir, true);
    await runZonedGuarded(() async {
      f.schedule(() => {'v': 1});
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }, (e, _) => unhandled.add(e));
    expect(unhandled, isEmpty);
    expect(f.error, isNotNull);
    expect(told, greaterThan(0));
    await readOnly(dir, false);
    for (var i = 0; i < 40 && f.error != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(f.error, isNull, reason: 'the retry saved it');
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 1});
  }, skip: Platform.isWindows ? 'chmod' : null);

  test('a save that fails for another reason than the disk keeps its data and says why', () async {
    final f = JsonFile(path);
    var v = double.nan;
    f.schedule(() => {'v': v});
    await expectLater(f.flush(), throwsA(isA<JsonUnsupportedObjectError>()));
    expect(f.error, isNotNull);
    expect(f.unsaved, isTrue);
    v = 1;
    await f.retry();
    expect((f.error, f.unsaved), (null, false));
    expect(jsonDecode(File(path).readAsStringSync()), {'v': 1});
  });

  test('errors in words', () {
    FileSystemException e(int code) => FileSystemException('x', 'p', OSError('raw $code', code));
    expect(describeFileError(e(28)), 'the disk is full');
    expect(describeFileError(e(30)), 'the folder is read-only');
    expect(describeFileError(e(13)), "Hon isn't allowed to write there");
    expect(describeFileError(e(13), reading: true), "Hon isn't allowed to read it");
    expect(describeFileError(e(5)), 'raw 5');
    expect(describeFileError(const FileSystemException('Cannot write')), 'Cannot write');
  }, skip: Platform.isWindows ? 'POSIX error numbers' : null);
}
