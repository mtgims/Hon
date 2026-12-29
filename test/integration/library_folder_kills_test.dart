// A move killed again and again at any moment, on libraries full of names that clash: every file
// is still somewhere, and once it's done every title shows. HON_MOVE_SEEDS=from-to tries more.
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/work.dart';
import 'package:path/path.dart' as p;

import '../support/fake_storage.dart';
import '../support/harness.dart';

const _names = ['A', 'A (2)', 'a b', 'B', 'B (2)', 'C'];

/// Files with contents of their own, so each can be told from the others wherever it ends up.
void _fill(String root, String whose, Random r) {
  var n = 0;
  void put(String at, {String? text}) {
    File(p.join(root, at))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text ?? '$whose ${n++} ${'x' * r.nextInt(3000)}');
  }

  void title(String at) {
    switch (r.nextInt(5)) {
      case 0 || 1:
        put('$at.cbz');
        if (r.nextInt(4) == 0) put('$at.cbz.json');
      case 2 || 3:
        for (var i = 0; i <= r.nextInt(4); i++) {
          put('$at/00$i.png');
        }
        if (r.nextInt(4) == 0) put('$at/notes.txt');
      default:
        put('$at/.incomplete', text: '');
        put('$at/000.png');
    }
  }

  for (final name in _names) {
    if (r.nextInt(3) == 0) continue;
    if (r.nextBool()) {
      title(name);
      continue;
    }
    // The same series may be on both sides, or another by its name.
    final id = r.nextBool() ? 'shared $name' : '$whose $name';
    if (r.nextInt(4) != 0) put('$name/info.json', text: '{"source":"x","id":"$id","title":"$name","kind":"series"}');
    for (var i = 0; i <= r.nextInt(5); i++) {
      title('$name/${r.nextInt(6)}');
    }
  }
}

/// What the titles the library shows hold.
Set<String> _shown(Library library) => {
      for (final it in library.items)
        for (final t in it.isSeries ? it.chapters : [it])
          if (t.isArchive)
            File(t.path).readAsStringSync()
          else
            for (final f in Directory(t.path).listSync().whereType<File>())
              if (p.extension(f.path) == '.png') f.readAsStringSync(),
    };

Set<String> _contents(Iterable<String> roots) => {
      for (final d in roots)
        if (Directory(d).existsSync())
          for (final f in Directory(d).listSync(recursive: true).whereType<File>()) f.readAsStringSync(),
    };

Future<void> _move((String, String, bool) a) async {
  for (final u in planMove(a.$1, a.$2)) {
    try {
      await bringUnit(u, rename: a.$3);
    } on FileSystemException {
      // What a killed run left is tried by the next.
    }
  }
}

void main() {
  final range = (Platform.environment['HON_MOVE_SEEDS'] ?? '0-25').split('-').map(int.parse).toList();
  for (final slow in [true, false]) {
    test('a move killed at any moment loses nothing: ${slow ? 'copied' : 'renamed'}', () async {
      for (var seed = range[0]; seed < range[1]; seed++) {
        final r = Random(seed), h = await Harness.start();
        final phone = FakeStorage(await Directory.systemTemp.createTemp('hon_shared'))..isAllowed = true;
        final app = await h.open(storage: phone);
        final home = await phone.home(), roots = [h.libraryDir, home];
        _fill(h.libraryDir, 'old', r);
        _fill(home, 'new', r);
        final all = _contents(roots);
        await app.folder.use(home, bring: true);
        final titles = _shown(app.library);

        for (var kill = 0; kill < 6; kill++) {
          final over = ReceivePort();
          final run = await Isolate.spawn(_move, (h.libraryDir, home, !slow), onExit: over.sendPort);
          await Future<void>.delayed(Duration(microseconds: r.nextInt(12000)));
          run.kill(priority: Isolate.immediate);
          await over.first;
          final gone = all.difference(_contents(roots));
          expect(gone, isEmpty, reason: 'seed $seed, after kill $kill');
        }

        await app.folder.bringRest(Stop());
        expect(all.difference(_contents(roots)), isEmpty, reason: 'seed $seed, at the end');
        expect(app.folder.rest, isEmpty);
        expect(titles.difference(_shown(app.library)), isEmpty, reason: 'seed $seed: titles not shown from the new folder');
        await h.close(app);
        await phone.dir.delete(recursive: true);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
