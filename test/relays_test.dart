import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/sync_keys.dart';

import 'support/fake_relay.dart';

Uint8List bytes(int n, [int seed = 1]) => Uint8List.fromList([for (var i = 0; i < n; i++) (i * 31 + seed) % 256]);

Future<void> until(bool Function() test, {Duration within = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(within);
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final key = SyncKey(bytes(32));

  Future<FakeRelay> relay() async {
    final r = await FakeRelay.start();
    addTearDown(r.close);
    return r;
  }

  (Room, List<Left>) room(List<FakeRelay> on, {SyncKey? k, int most = 4}) {
    final heard = <Left>[];
    final r = Room(k ?? key, relays: [for (final f in on) f.url], connect: (u) => WebSocket.connect('$u'), onNotice: heard.add, most: most, again: const Duration(milliseconds: 200));
    addTearDown(r.close);
    return (r..open(), heard);
  }

  test('a notice reaches a device there already, and one that comes later', () async {
    final r = await relay();
    final (a, _) = room([r]);
    final (_, there) = room([r]);
    await until(() => r.connections == 2);
    await a.leave('hello', bytes(10), notice: true);
    await until(() => there.isNotEmpty);
    final (_, later) = room([r]);
    await until(() => later.isNotEmpty);
    for (final l in [there.single, later.single]) {
      expect(l.name, 'hello');
      expect(l.data, bytes(10));
    }
  });

  test('the newest under a name takes the place of the last, also within one second', () async {
    final r = await relay();
    final (a, _) = room([r]);
    for (var i = 1; i <= 3; i++) {
      await a.leave('state', bytes(5, i));
    }
    expect(r.events, hasLength(1));
    expect(await a.fetch(['state', 'nothing']), {'state': bytes(5, 3)});
  });

  test('with the clock put back, what is left still takes the place of the last', () async {
    final r = await relay();
    final (a, heard) = room([r]);
    r.events.clear();
    // The notice last, as SyncLink does: it's never older than what it tells of.
    await a.leave('piece', bytes(3));
    await a.leave('said', bytes(3), notice: true);
    for (final e in r.events.values) {
      e['created_at'] = (e['created_at'] as int) + 3600;
    }
    a.close();
    final (b, again) = room([r]);
    await until(() => again.isNotEmpty);
    b.after(again.single.at);
    await b.leave('piece', bytes(4));
    expect(await b.fetch(['piece']), {'piece': bytes(4)});
    expect(heard, hasLength(1));
  });

  test('the most one thing can hold fits a relay that takes 64 KB', () async {
    final r = await relay();
    final (a, _) = room([r]);
    await a.leave('big', bytes(Room.mostBytes));
    expect((await a.fetch(['big']))['big'], bytes(Room.mostBytes));
    expect(() => a.leave('big', bytes(Room.mostBytes + 1)), throwsArgumentError);
  });

  test('a relay that is down or refuses gives its place to the next', () async {
    final down = await relay()..down = true, no = await relay()..refuses = 'blocked: not on the list', good = await relay();
    final (a, _) = room([down, no, good], most: 1);
    await a.leave('x', bytes(3));
    expect(good.events, hasLength(1));
  });

  test('when no relay keeps it, it says why', () async {
    final no = await relay()..refuses = 'blocked: not on the list';
    final (a, _) = room([no]);
    final w = Stopwatch()..start();
    await expectLater(a.leave('x', bytes(3)), throwsA(isA<RelaysFailed>().having((e) => e.why, 'why', contains('blocked: not on the list'))));
    expect(w.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a relay that never answers does not hold up the others', () async {
    final silent = await relay()..silent = true, good = await relay();
    final (a, _) = room([silent, good]);
    final w = Stopwatch()..start();
    await a.leave('x', bytes(3));
    expect(w.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('told to slow down, it waits and sends the rest', () async {
    final r = await relay()..perSecond = 5;
    final (a, _) = room([r]);
    await Future.wait([for (var i = 0; i < 8; i++) a.leave('p$i', bytes(4, i))]);
    expect(r.events, hasLength(8));
  });

  test('cut off, it connects again and hears what it missed, once', () async {
    final r = await relay();
    final (a, _) = room([r]);
    final (_, heard) = room([r]);
    await a.leave('one', bytes(3), notice: true);
    await until(() => heard.length == 1);
    await r.hangUp();
    await a.leave('two', bytes(4), notice: true);
    await until(() => heard.length == 2);
    expect([for (final l in heard) l.name], ['one', 'two']);
  });

  test('what one relay lost comes from another', () async {
    final loses = await relay()..forgets = true, keeps = await relay();
    final (a, _) = room([loses, keeps]);
    await until(() => a.inUse.length == 2);
    await a.leave('x', bytes(6));
    await until(() => keeps.events.isNotEmpty);
    expect(await a.fetch(['x']), {'x': bytes(6)});
  });

  test('a relay sees no name and no content, and can not swap one thing for another', () async {
    final r = await relay();
    final (a, heard) = room([r]);
    await a.leave('secret name', Uint8List.fromList('Berserk'.codeUnits), notice: true);
    await a.leave('other', bytes(3), notice: true);
    await until(() => heard.length == 2);
    expect('${r.sent}', isNot(contains('secret name')));
    expect('${r.sent}', isNot(contains('Berserk')));
    final [one, two] = r.events.values.toList();
    final kept = one['content'];
    one['content'] = two['content'];
    expect(await a.fetch(['secret name']), isEmpty);
    one['content'] = kept;
    expect(await a.fetch(['secret name']), hasLength(1));
  });

  for (final (what, floods) in [
    ('one endless message', <Object>['x' * (Room.mostMessage + 1)]),
    ('things without end', <Object>[for (var i = 0; i <= Room.mostEvents; i++) {'id': '$i', 'created_at': 1, 'tags': [['d', '$i']], 'content': ''}]),
  ]) {
    test('a relay that sends $what is left', () async {
      final bad = await relay()..floods = floods;
      final (a, _) = room([bad]);
      await until(() => a.lastFailure.contains('too much'));
      expect(a.inUse, isEmpty);
    });
  }

  test('another key hears and finds nothing', () async {
    final r = await relay();
    final (a, _) = room([r]);
    final (b, heard) = room([r], k: SyncKey(bytes(32, 9)));
    await a.leave('x', bytes(3), notice: true);
    expect(await b.fetch(['x']), isEmpty);
    expect(heard, isEmpty);
  });

  test('closed while a relay is still answering, nothing stays open', () async {
    final silent = await relay()..silent = true;
    final (a, _) = room([silent]);
    await until(() => silent.connections == 1);
    final left = expectLater(a.leave('x', bytes(3)), throwsA(isA<RelaysFailed>()));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    a.close();
    await left;
    expect(a.inUse, isEmpty);
  });
}
