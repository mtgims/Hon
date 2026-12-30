import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/nearby.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/work.dart';

import 'support/tap.dart';

Future<void> until(bool Function() test, {Duration within = const Duration(seconds: 8)}) async {
  final end = DateTime.now().add(within);
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Uint8List frame(List<int> b) => Uint8List.fromList([...(ByteData(4)..setUint32(0, b.length)).buffer.asUint8List(), ...b]);

void main() {
  final key = SyncKey.random();

  (Nearby, Door, List<(NearPeer, int)>, List<(Map, Uint8List?)>) device(String name, {List<SyncKey>? keys, bool listens = true, List<int> listenOn = const [0]}) {
    final n = Nearby(listens: listens, listenOn: listenOn, networks: () async => ['127.0.0.1']), peers = <(NearPeer, int)>[], heard = <(Map, Uint8List?)>[];
    final d = Door(keys: () => keys ?? [key], hello: () async => {'name': name}, onPeer: (p, i) {
      peers.add((p, i));
      p.onMessage = (m, b) => heard.add((m, b));
    });
    addTearDown(() {
      n.leave(d);
      for (final (p, _) in peers) {
        p.close();
      }
    });
    return (n, d, peers, heard);
  }

  Future<Address> at(Nearby n) async => (await n.addresses()).single;

  test('two devices with the same key meet and talk both ways, big things whole', () async {
    final (a, da, pa, ha) = device('A');
    final (b, db, pb, hb) = device('B', listens: false);
    await a.open(da);
    await b.open(db);
    expect(await b.addresses(), isEmpty);
    expect(await b.call(db, await at(a)), isTrue);
    expect((pa.single.$1.hello['name'], pb.single.$1.hello['name']), ('B', 'A'));
    final big = Uint8List.fromList(List.generate(300000, (i) => i * 7 % 251));
    unawaited(pa.single.$1.send({'n': 1}, big));
    unawaited(pa.single.$1.send({'n': 2}));
    unawaited(pb.single.$1.send({'n': 3}, Uint8List(0)));
    await until(() => hb.length == 2 && ha.length == 1);
    expect([for (final h in hb) h.$1['n']], [1, 2]);
    expect(hb.first.$2, big);
    expect(ha.single.$2, isEmpty);
  });

  test('another key gets nothing but 32 random bytes', () async {
    final (a, da, pa, _) = device('A');
    final (b, db, pb, _) = device('B', keys: [SyncKey.random()]);
    await a.open(da);
    await b.open(db);
    final tap = await Tap.on((await at(a)).port);
    expect(await b.call(db, (host: '127.0.0.1', port: tap.port)), isFalse);
    expect(pa, isEmpty);
    expect(pb, isEmpty);
    expect(tap.toCaller, hasLength(4 + 32));
  });

  test('a device still on an older key is known by it, whoever calls', () async {
    final old = SyncKey.random();
    final (a, da, pa, _) = device('A', keys: [key, old]);
    final (b, db, pb, _) = device('B', keys: [old]);
    await a.open(da);
    await b.open(db);
    expect(await b.call(db, await at(a)), isTrue);
    expect(pa.single.$2, 1);
    expect(await a.call(da, await at(b)), isTrue);
    expect(pa.last.$2, 1);
    expect([for (final p in pb) p.$2], [0, 0]);
  });

  test('what was said once can not be said again, and no name shows', () async {
    final (a, da, pa, ha) = device('Annas tablet');
    final (b, db, pb, _) = device('Bens phone');
    await a.open(da);
    await b.open(db);
    final port = (await at(a)).port, tap = await Tap.on(port);
    await b.call(db, (host: '127.0.0.1', port: tap.port));
    unawaited(pb.single.$1.send({'said': 'once'}));
    await until(() => ha.length == 1);
    for (final way in [tap.toServer, tap.toCaller]) {
      expect(String.fromCharCodes(way), isNot(anyOf(contains('Annas'), contains('Bens'), contains('once'))));
    }
    final again = await Socket.connect('127.0.0.1', port);
    var ended = false;
    again
      ..listen((_) {}, onDone: () => ended = true, onError: (_) => ended = true)
      ..add(tap.toServer);
    unawaited(again.done.then((_) {}, onError: (_) {}));
    await until(() => ended);
    expect((pa.length, ha.length), (1, 1));
  });

  test('changed on the way, the connection ends and nothing of it is taken', () async {
    final (a, da, pa, ha) = device('A');
    final (b, db, pb, _) = device('B');
    await a.open(da);
    await b.open(db);
    final tap = await Tap.on((await at(a)).port);
    await b.call(db, (host: '127.0.0.1', port: tap.port));
    tap.change = (x) => Uint8List.fromList(x)..[x.length - 1] ^= 1;
    unawaited(pb.single.$1.send({'said': 'once'}, Uint8List(100000)));
    await until(() => !pa.single.$1.open);
    expect(ha, isEmpty);
  });

  test('who says nothing is let go, and does not keep others out', () async {
    final (a, da, pa, _) = device('A');
    final (b, db, _, _) = device('B');
    await a.open(da);
    await b.open(db);
    final to = await at(a);
    var ended = 0;
    for (var i = 0; i < 12; i++) {
      final s = await Socket.connect('127.0.0.1', to.port);
      s.listen((_) {}, onDone: () => ended++, onError: (_) => ended++);
      unawaited(s.done.then((_) {}, onError: (_) {}));
      addTearDown(s.destroy);
    }
    await until(() => ended == 12);
    expect(await b.call(db, to), isTrue);
    expect(pa, hasLength(1));
  });

  test('who announces too much is let go before it is read', () async {
    final (a, da, pa, _) = device('A');
    await a.open(da);
    final s = await Socket.connect('127.0.0.1', (await at(a)).port);
    var ended = false;
    s
      ..listen((_) {}, onDone: () => ended = true, onError: (_) => ended = true)
      ..add((ByteData(4)..setUint32(0, 1 << 30)).buffer.asUint8List());
    unawaited(s.done.then((_) {}, onError: (_) {}));
    await until(() => ended, within: const Duration(seconds: 2));
    expect(pa, isEmpty);
  });

  test('called where something else listens, it gives up in time', () async {
    final silent = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(silent.close);
    silent.listen((s) => addTearDown(s.destroy));
    final other = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(other.close);
    final rnd = Random(1);
    other.listen((s) => s
      ..add(frame([for (var i = 0; i < 32; i++) rnd.nextInt(256)]))
      ..add(frame(List.filled(500, 65)))
      ..listen((_) {}));
    final (b, db, pb, _) = device('B');
    await b.open(db);
    final w = Stopwatch()..start();
    expect(await Future.wait([for (final s in [silent, other]) b.call(db, (host: '127.0.0.1', port: s.port))]), [false, false]);
    expect(w.elapsed, lessThan(const Duration(seconds: 8)));
    expect(pb, isEmpty);
  });

  test('the next port is used when one is taken', () async {
    final taken = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    addTearDown(taken.close);
    final n = Nearby(listens: true, listenOn: [taken.port, 0], networks: () async => ['192.168.7.7']), d = Door(keys: () => [key], hello: () async => {}, onPeer: (_, _) {});
    addTearDown(() => n.leave(d));
    await n.open(d);
    expect((await n.addresses()).single.port, isNot(taken.port));
  });

  test('left and opened again at once, also with somebody connected, it keeps its port', () async {
    final free = await ServerSocket.bind(InternetAddress.anyIPv4, 0), port = free.port;
    await free.close();
    final n = Nearby(listens: true, listenOn: [port, 0], networks: () async => ['127.0.0.1']);
    final peers = <NearPeer>[], d = Door(keys: () => [key], hello: () async => {}, onPeer: (p, _) => peers.add(p));
    addTearDown(() => n.leave(d));
    final (b, db, pb, _) = device('B', listens: false);
    await b.open(db);
    // Closing a port takes a moment of its own, most of all on a busy device.
    for (var i = 0; i < 300; i++) {
      await n.open(d);
      expect((await n.addresses()).single.port, port, reason: 'round $i');
      n.leave(d);
    }
    for (var i = 0; i < 5; i++) {
      await n.open(d);
      expect((await n.addresses()).single.port, port);
      expect(await b.call(db, (host: '127.0.0.1', port: port)), isTrue);
      n.leave(d);
    }
    for (final p in peers) {
      p.close();
    }
    expect(pb, hasLength(5));
  });

  test('a search tries each address of the home network, and ends once stopped', () async {
    final other = Nearby(listens: true, listenOn: [0], networks: () async => ['127.0.0.77']);
    final d = Door(keys: () => [key], hello: () async => {}, onPeer: (_, _) {});
    addTearDown(() => other.leave(d));
    await other.open(d);
    final (a, da, pa, _) = device('A', listens: false, listenOn: [(await at(other)).port]);
    await a.open(da);
    await a.search(da, Stop(), enough: () => pa.isNotEmpty);
    expect(pa.length, inInclusiveRange(1, 32));
    final stop = Stop()..stop();
    await expectLater(a.search(da, stop, enough: () => false), throwsA(isA<Stopped>()));
  });

  test('only addresses of a home network are taken from what is typed', () {
    expect(addressIn(' 192.168.1.5 '), (host: '192.168.1.5', port: 47813));
    expect(addressIn('10.0.0.2:47814'), (host: '10.0.0.2', port: 47814));
    expect(addressIn('172.16.0.1'), isNotNull);
    for (final no in ['172.32.0.1', '8.8.8.8', '127.0.0.1', '192.168.1', '192.168.1.300', '192.168.1.5:0', '192.168.1.5:99999', 'example.com', '']) {
      expect(addressIn(no), isNull, reason: no);
    }
  });
}
