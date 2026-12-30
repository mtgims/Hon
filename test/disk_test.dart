import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/disk.dart';
import 'package:path/path.dart' as p;

int _readAway((String, SendPort) x) {
  x.$2.send(null);
  return readFile(File(x.$1)).length;
}

Future<int> _run(String path, SendPort started) => Isolate.run(() => _readAway((path, started)));

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('disk'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a file that keeps its reader waiting holds up nobody else', () async {
    // A pipe whose other end says nothing for two seconds, like a drive that has to spin up.
    final path = p.join(dir.path, 'slow');
    expect((await Process.run('mkfifo', [path])).exitCode, 0);
    final drive = await Process.start('sh', ['-c', 'exec 3>"\$1"; sleep 2; printf page >&3', 'sh', path]);
    final started = ReceivePort(), clock = Stopwatch()..start();
    final read = _run(path, started.sendPort);
    await started.first;
    var last = clock.elapsedMilliseconds, worst = 0, going = true;
    unawaited(read.whenComplete(() => going = false));
    while (going) {
      // Garbage, for the collector to want every isolate to pause.
      for (var i = 0; i < 20000; i++) {
        [i, '$i'].length;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      worst = max(worst, clock.elapsedMilliseconds - last);
      last = clock.elapsedMilliseconds;
    }
    expect(await read, 4);
    expect(clock.elapsedMilliseconds, greaterThan(1500), reason: 'the read never waited');
    expect(worst, lessThan(1000));
    await drive.exitCode;
  }, skip: Platform.isWindows ? 'no named pipes to read as files' : false);

  test('a file is read whole, and text that is not UTF-8 fails as a file does', () {
    final f = File(p.join(dir.path, 'f'))..writeAsBytesSync(List.generate(200000, (i) => i % 251));
    expect(readFile(f), f.readAsBytesSync());
    expect(readFile(f..writeAsBytesSync(const [])), isEmpty);
    expect(readText(f..writeAsStringSync('Capítulo 魔')), 'Capítulo 魔');
    expect(() => readText(f..writeAsBytesSync(const [0xC3, 0x28])), throwsA(isA<FileSystemException>()));
    expect(() => readFile(File(p.join(dir.path, 'none'))), throwsA(isA<PathNotFoundException>()));
  });

  test('an archive holds each file as it was added, stored, and reads back', () async {
    final path = p.join(dir.path, 'a.cbz'), r = Random(1);
    final big = Uint8List.fromList(List.generate(300000, (_) => r.nextInt(256)));
    await writeArchive(path, (add) async {
      await add(ArchiveFile.bytes('001.jpg', big));
      await add(ArchiveFile.bytes('002.jpg', Uint8List(0)));
      await add(ArchiveFile.bytes('info.json', utf8.encode('{"title":"Ñ"}')));
    });
    final input = openArchive(path);
    final files = ZipDecoder().decodeStream(input, verify: true).files;
    expect([for (final f in files) f.name], ['001.jpg', '002.jpg', 'info.json']);
    expect(files[0].content, big);
    expect(files[1].content, isEmpty);
    expect(utf8.decode(files[2].content), '{"title":"Ñ"}');
    input.closeSync();
    expect(File(path).lengthSync(), greaterThan(300000));
    if (!Platform.isWindows) expect((await Process.run('unzip', ['-t', path])).exitCode, 0);
  });
}
