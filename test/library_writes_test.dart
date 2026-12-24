import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library_writes.dart';
import 'package:hon/core/work.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late File journal;
  late LibraryWrites writes;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-writes');
    journal = File(p.join(dir.path, 'cache', 'journal'));
    writes = LibraryWrites(journal);
  });
  tearDown(() => dir.delete(recursive: true));
  String at(String path) => p.joinAll([dir.path, 'Library', ...path.split('/')]);
  Future<void> idle() => Future<void>.delayed(const Duration(milliseconds: 20));

  test('a change of the folder waits for the title being written, and holds the next one back', () async {
    final log = <String>[], first = Completer<void>(), change = Completer<void>();
    final a = writes.title((_) async {
      log.add('a');
      await first.future;
      log.add('a done');
    });
    final whole = writes.whole(() async {
      log.add('folder');
      await change.future;
    });
    final b = writes.title((_) async => log.add('b'));
    await idle();
    expect(log, ['a']);
    expect(writes.open, isFalse);
    first.complete();
    await a;
    await idle();
    expect(log, ['a', 'a done', 'folder']);
    change.complete();
    await Future.wait([whole, b]);
    expect(log, ['a', 'a done', 'folder', 'b']);
    expect(writes.open, isTrue);
  });

  test('a write that can wait long gives way, and hears when the folder is open again', () async {
    final stop = Stop();
    var opened = 0;
    writes.onOpen = () => opened++;
    final long = writes.title((_) => stop.wait(const Duration(hours: 1)), giveWay: () => stop.stop(StopReason.paused));
    final gone = expectLater(long, throwsA(isA<Stopped>()));
    await writes.whole(() async => expect(opened, 0));
    await gone;
    expect(opened, 1);
  });

  test('two changes of the folder take turns, also when the first fails', () async {
    final log = <int>[];
    final first = writes.whole<void>(() async {
      await idle();
      log.add(1);
      throw const FormatException();
    });
    final second = writes.whole(() async => log.add(2));
    await expectLater(first, throwsFormatException);
    await second;
    expect(log, [1, 2]);
    expect(writes.open, isTrue);
  });

  test('writes to one series take turns; others go on beside them', () async {
    final log = <String>[], go = Completer<void>();
    final a = writes.title((_) async {
      await go.future;
      log.add('a');
    }, series: 's');
    final b = writes.title((_) async => log.add('b'), series: 's');
    await writes.title((_) async => log.add('other'), series: 't');
    go.complete();
    await Future.wait([a, b]);
    expect(log, ['other', 'a', 'b']);
  });

  test('a write stopped while it waits its turn never starts', () async {
    final change = Completer<void>(), stop = Stop();
    final whole = writes.whole(() => change.future);
    var ran = false;
    final waiting = expectLater(writes.title((_) async => ran = true, stop: stop), throwsA(isA<Stopped>()));
    await idle();
    stop.stop();
    await waiting;
    change.complete();
    await whole;
    expect(ran, isFalse);
  });

  test('a name is one write\'s until it ends', () async {
    final go = Completer<void>();
    final a = writes.title((w) async {
      expect(w.claim(at('Akira')), isTrue);
      await go.future;
    });
    await writes.title((w) async {
      expect((w.claim(at('akira')), w.claim(at('Domu'))), (false, true));
    });
    go.complete();
    await a;
    await writes.title((w) async => expect(w.claim(at('Akira')), isTrue));
  });

  test('what a failed write made is gone, with the folders made for it', () async {
    Directory(at('kept')).createSync(recursive: true);
    await expectLater(writes.title((w) async {
      await w.folder(at('site/New'));
      File(await w.archive(at('kept/x.cbz'))).writeAsStringSync('half');
      expect(journal.readAsLinesSync(), [at('site/New'), '${at('kept/x.cbz')}.part']);
      throw const FormatException();
    }), throwsFormatException);
    expect([for (final e in Directory(at('')).listSync(recursive: true)) p.basename(e.path)], ['kept']);
    expect(journal.existsSync(), isFalse);
  });

  test('a crash leaves only what the next start drops, never a finished title', () async {
    final hanging = Completer<void>();
    unawaited(writes.title((w) async {
      File(await w.archive(at('done.cbz'))).writeAsStringSync('whole');
      await w.finish();
      File(await w.archive(at('half.cbz'))).writeAsStringSync('ha');
      await w.folder(at('Half'));
      hanging.complete();
      await Completer<void>().future;
    }));
    await hanging.future;
    expect(File('${at('half.cbz')}.part').existsSync(), isTrue);
    // A download's own unfinished folder goes on later.
    Directory(at('Download')).createSync();
    File(at('Download/.incomplete')).writeAsStringSync('site:1');
    journal.writeAsStringSync('${at('Download')}\n${at('done.cbz')}.part\n', mode: FileMode.append);
    await LibraryWrites(journal).tidy();
    expect({for (final e in Directory(at('')).listSync()) p.basename(e.path)}, {'done.cbz', 'Download'});
    expect(journal.existsSync(), isFalse);
  });
}
