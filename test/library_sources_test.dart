import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library_sources.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';

import 'best_versions_test.dart' show series, upTo;
import 'library_move_test.dart' show Site;

/// Its titles' pages throw [error], or never come without one.
class Failing extends Site {
  Failing(String id, [this.error]) : super(id, const []);
  final Exception? error;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async {
    opened.add(g.id);
    return error == null ? await Completer<Gallery>().future : throw error!;
  }
}

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hon-sources');
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  tearDown(() async {
    await app.flush();
    dir.deleteSync(recursive: true);
  });

  Future<Map<String, SourceHealth>> health(List<Site> sites) async {
    for (final s in sites) {
      app.sources[s.id] = s;
    }
    final l = LibrarySources(app.shelf, app.sources);
    addTearDown(l.dispose);
    await l.check();
    return {for (final s in l.all) s.id: s.health};
  }

  test('sources are listed with their titles, those uninstalled first, without the user\'s own files', () async {
    app.shelf.addAll([
      for (final n in ['One', 'Two', 'Three']) series('a', n, numbers: upTo(1)),
      series('b', 'One', numbers: upTo(1)),
      series('gone', 'One', numbers: upTo(1)),
      series('local', 'One', numbers: upTo(1)),
    ]);
    app.sources['a'] = Site('a', const []);
    app.sources['b'] = Site('b', const []);
    final l = LibrarySources(app.shelf, app.sources);
    addTearDown(l.dispose);
    expect([for (final s in l.all) (s.id, s.titles, s.health)], [('gone', 1, SourceHealth.uninstalled), ('a', 3, SourceHealth.unknown), ('b', 1, SourceHealth.unknown)]);
  });

  test("a site that fails isn't answering; one that lacks the title or wants a sign-in is", () async {
    app.shelf.addAll([for (final s in ['up', 'down', 'lost', 'login']) for (final n in ['One', 'Two', 'Three']) series(s, n, numbers: upTo(1))]);
    final down = Failing('down', SourceException('HTTP 503'));
    expect(
        await health([
          Site('up', [for (final n in ['One', 'Two', 'Three']) series('up', n, numbers: upTo(1))]),
          down,
          Failing('lost', SourceException('gone', code: 'notFound')),
          Failing('login', SourceException('sign in', code: 'login')),
        ]),
        {'up': SourceHealth.answers, 'down': SourceHealth.silent, 'lost': SourceHealth.answers, 'login': SourceHealth.answers});
    expect(down.opened, hasLength(2));
  });

  test('with none answering it is the connection, and no source is blamed', () async {
    app.shelf.addAll([series('x', 'One', numbers: upTo(1)), series('y', 'One', numbers: upTo(1))]);
    expect(await health([Failing('x', const SocketException('offline')), Failing('y', const SocketException('offline'))]), {'x': SourceHealth.unknown, 'y': SourceHealth.unknown});
  });

  test('leaving the page stops the check', () async {
    app.shelf.add(series('stuck', 'One', numbers: upTo(1)));
    app.sources['stuck'] = Failing('stuck');
    final l = LibrarySources(app.shelf, app.sources);
    final checking = l.check();
    await Future<void>.delayed(Duration.zero);
    l.dispose();
    await checking;
  });
}
