import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/linking.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/nearby.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/sync.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/sync_link.dart';
import 'package:hon/core/work.dart';

import 'support/device.dart';
import 'support/fake_relay.dart';
import 'support/tap.dart';

const quick = (quiet: Duration(milliseconds: 100), most: Duration(seconds: 1), echo: Duration(milliseconds: 300), again: Duration(milliseconds: 200), first: Duration(seconds: 2));

Future<void> until(FutureOr<bool> Function() test, {String? reason, Duration within = const Duration(seconds: 12)}) async {
  final end = DateTime.now().add(within);
  while (!await test()) {
    if (DateTime.now().isAfter(end)) fail(reason ?? 'it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class Counted extends Sync {
  Counted(super.shelf, super.history);
  int takes = 0;

  /// The next look at where changes stand answers this much later, as a busy database does.
  Duration slow = Duration.zero;
  @override
  Future<({String device, int last})> place() async {
    final p = await super.place(), wait = slow;
    slow = Duration.zero;
    await Future<void>.delayed(wait);
    return p;
  }

  @override
  Future<Taken> take(Uint8List theirs, {bool joining = false, bool removals = false, bool keep = false}) {
    takes++;
    return super.take(theirs, joining: joining, removals: removals, keep: keep);
  }
}

typedef Linked = ({SyncLink link, Nearby near, List<SyncKeys?> keys, Counted sync});

void main() {
  late Directory dir;
  var relays = <String>[];
  setUp(() async {
    Nearby.atHome = (h) => h == '127.0.0.1';
    dir = await Directory.systemTemp.createTemp('hon-near');
    relays = [];
  });
  tearDown(() async {
    Nearby.atHome = isPrivate;
    await dir.delete(recursive: true);
  });

  Room rooms(SyncKey key, void Function(Left) onNotice, {void Function()? onReady}) =>
      Room(key, relays: relays, connect: (u) => WebSocket.connect('$u'), onNotice: onNotice, onReady: onReady, again: const Duration(milliseconds: 200));

  // Not Hon's own ports, which tests running beside this one may have taken.
  Future<int> freePort() async {
    final free = await ServerSocket.bind(InternetAddress.anyIPv4, 0), port = free.port;
    await free.close();
    return port;
  }

  // One port for as long as it runs, as Hon has.
  Future<Nearby> nearby({bool listens = true, int? port, String address = '127.0.0.1'}) async {
    final p = port ?? await freePort();
    return Nearby(listens: listens, listenOn: [p], networks: () async => [address]);
  }

  Future<Address> at(Nearby n) async => (await n.addresses()).single;
  final shared = SyncKey.random();
  final x = title('x'), y = title('y');

  Future<Linked> link(Device d, String name, {SyncKeys? keys, bool listens = true, bool joining = false}) async {
    final given = <SyncKeys?>[keys ?? SyncKeys(shared, DeviceKey.random())], n = await nearby(listens: listens), sync = Counted(d.shelf, d.history);
    final l = SyncLink(sync: sync, file: JsonFile('${dir.path}/$name.json'), keys: given.first!, name: name, rooms: rooms, times: quick, nearby: () => n, onKeys: (k) async => given.add(k));
    addTearDown(() async {
      l.close();
      await l.file.flush();
    });
    await l.open(joining: joining);
    return (link: l, near: n, keys: given, sync: sync);
  }

  Future<void> quit(Linked l) async {
    l.link.close();
    await l.link.file.flush();
  }

  Future<void> same(List<Device> all) => until(() async => {for (final d in all) await d.state()}.length == 1, reason: 'they never got the same');

  test('with no relay, a device nobody can call calls the other, and changes go both ways', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    final la = await link(a, 'Phone'), lb = await link(b, 'PC', listens: false);
    expect(await lb.link.reach(await at(la.near)), isTrue);
    await until(() => b.shelf.entries.containsKey('site:x'));
    b.history.record(ch(x, 1), 7);
    await until(() => a.at(ch(x, 1))?.page == 7);
    b.shelf.add(y);
    a.shelf.remove('site:x');
    await same([a, b]);
    expect(a.shelf.entries.keys, ['site:y']);
    expect((la.link.devices.single.name, la.link.devices.single.near), ('PC', true));
    expect(lb.link.devices.single.name, 'Phone');
    expect((la.link.failure, lb.link.failure), (null, null));
  });

  test('they find each other again where they last met, and only what is new goes over', () async {
    final a = await Device.make(), b = await Device.make(), kb = SyncKeys(shared, DeviceKey.random());
    a.shelf.addAll([for (var i = 0; i < 1500; i++) Gallery(source: 'site', id: '$i', title: SyncKey.random().relay.public, kind: 'series')]);
    final la = await link(a, 'A');
    var lb = await link(b, 'B', keys: kb, listens: false);
    final tap = await Tap.on((await at(la.near)).port);
    await lb.link.reach((host: '127.0.0.1', port: tap.port));
    await until(() => b.shelf.entries.length == 1500);
    await quit(lb);
    final first = tap.toCaller.length;
    expect(first, greaterThan(50000));
    a.shelf.add(y);
    lb = await link(b, 'B', keys: kb, listens: false);
    await until(() => b.shelf.entries.length == 1501);
    expect(tap.toCaller.length - first, lessThan(10000));
  });

  test('beside a relay, nothing is taken twice', () async {
    final relay = await FakeRelay.start();
    addTearDown(relay.close);
    relays = [relay.url];
    final a = await Device.make(), b = await Device.make();
    final la = await link(a, 'A'), lb = await link(b, 'B');
    await until(() => la.link.leftAt != null && lb.link.leftAt != null && la.link.devices.isNotEmpty);
    await until(() => la.link.devices.single.near && lb.link.devices.single.near, reason: 'the relay should have told each where the other is');
    await Future<void>.delayed(const Duration(seconds: 1));
    final before = lb.sync.takes, sent = relay.sent.length;
    a.shelf.add(x);
    await until(() => b.shelf.entries.containsKey('site:x'));
    await until(() => relay.sent.length > sent);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(lb.sync.takes - before, 1);
  });

  test('asked twice at once how far its changes go, it does not start counting anew', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 1500; i++) Gallery(source: 'site', id: '$i', title: SyncKey.random().relay.public, kind: 'series')]);
    final la = await link(a, 'A'), lb = await link(b, 'B', listens: false);
    final tap = await Tap.on((await at(la.near)).port);
    await lb.link.reach((host: '127.0.0.1', port: tap.port));
    await until(() => b.shelf.entries.length == 1500);
    final first = tap.toCaller.length;
    la.sync.slow = const Duration(milliseconds: 400);
    final one = la.link.now();
    await until(() => la.sync.slow == Duration.zero);
    a.shelf.add(x);
    await Future.wait([one, la.link.now()]);
    await until(() => b.shelf.entries.length == 1501);
    a.shelf.add(y);
    await until(() => b.shelf.entries.length == 1502);
    expect(tap.toCaller.length - first, lessThan(20000));
  });

  test('relays that fail are no trouble while everyone is here, and are once they are not', () async {
    final relay = await FakeRelay.start();
    addTearDown(relay.close);
    relays = [relay.url];
    final a = await Device.make(), b = await Device.make();
    final la = await link(a, 'A'), lb = await link(b, 'B');
    await until(() => la.link.devices.isNotEmpty && la.link.devices.single.near);
    relay.refuses = 'blocked: closed for today';
    a.shelf.add(x);
    await until(() => b.shelf.entries.containsKey('site:x'));
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(la.link.failure, isNull);
    await quit(lb);
    a.shelf.add(y);
    await until(() => la.link.failure is RelaysFailed);
  });

  test('cut off halfway, nothing of it is taken, and the next time all of it is', () async {
    final a = await Device.make(), b = await Device.make();
    // Titles that don't compress, so it's cut off with much still to come.
    final random = Random(1);
    String title() => [for (var i = 0; i < 32; i++) random.nextInt(256).toRadixString(16)].join();
    a.shelf.addAll([for (var i = 0; i < 3000; i++) Gallery(source: 'site', id: '$i', title: title(), kind: 'series')]);
    final la = await link(a, 'A'), lb = await link(b, 'B', listens: false);
    final tap = await Tap.on((await at(la.near)).port);
    tap.cutAfter = 80000;
    await lb.link.reach((host: '127.0.0.1', port: tap.port));
    await until(() => tap.toCaller.length > 80000);
    await until(() => !lb.link.devices.single.near);
    expect((b.shelf.entries.length, lb.sync.takes), (0, 0));
    tap.cutAfter = null;
    await until(() => b.shelf.entries.length == 3000);
  });

  test('a new device adds what it has, and nothing goes', () async {
    final a = await Device.make(), b = await Device.make(on: false);
    a.shelf.add(x);
    a.shelf.remove('site:x');
    a.shelf.add(y);
    b.shelf.add(x);
    final la = await link(a, 'A'), lb = await link(b, 'B', joining: true, listens: false);
    await lb.link.reach(await at(la.near));
    await until(() => a.shelf.entries.length == 2);
    await same([a, b]);
  });

  test('changes that would take away much of the library wait for the user', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 40; i++) title('$i')]);
    final la = await link(a, 'A'), lb = await link(b, 'B', listens: false);
    await lb.link.reach(await at(la.near));
    await until(() => b.shelf.entries.length == 40);
    for (var i = 0; i < 30; i++) {
      a.shelf.remove('site:$i');
    }
    await until(() => lb.link.devices.single.removes?.titles == 30);
    expect(b.shelf.entries, hasLength(40));
    lb.link.answer(lb.link.devices.single.public, remove: true);
    await until(() => b.shelf.entries.length == 10);
  });

  test('with no relay, a device that was off hears of the new key, and the removed one that it is out', () async {
    final a = await Device.make(), b = await Device.make(), c = await Device.make();
    final kb = SyncKeys(shared, DeviceKey.random()), kc = SyncKeys(shared, DeviceKey.random());
    final la = await link(a, 'A');
    var lb = await link(b, 'B', keys: kb, listens: false), lc = await link(c, 'C', keys: kc, listens: false);
    final to = await at(la.near);
    await lb.link.reach(to);
    await lc.link.reach(to);
    await until(() => la.link.devices.where((d) => d.near).length == 2);
    await quit(lb);
    await quit(lc);
    await until(() => la.link.devices.every((d) => !d.near));
    await la.link.remove(la.link.devices.firstWhere((d) => d.name == 'B').public);
    expect(la.keys.last!.shared.bytes, isNot(shared.bytes));
    a.shelf.add(x);

    lc = await link(c, 'C', keys: kc, listens: false);
    await until(() => c.shelf.entries.containsKey('site:x'));
    expect(lc.keys.last!.shared.bytes, la.keys.last!.shared.bytes);
    lb = await link(b, 'B', keys: kb, listens: false);
    await until(() => lb.keys.last == null);
    expect(b.shelf.entries, isEmpty);
  });

  test('two devices link with no relay, by an address or by looking for each other', () async {
    for (final given in [true, false]) {
      final port = await freePort();
      final na = await nearby(port: port), nb = await (given ? nearby(listens: false) : nearby(listens: false, port: port, address: '127.0.0.250'));
      final o = LinkOffer(rooms, name: 'Phone', keys: SyncKeys(SyncKey.random(), DeviceKey.random()), nearby: na);
      addTearDown(o.close);
      if (given) await until(() async => (await na.addresses()).isNotEmpty);
      final join = joinWith(o.code, rooms, name: 'PC', stop: Stop(), nearby: nb, at: [if (given) await at(na)]);
      expect((await o.guest).name, 'PC');
      await o.accept();
      expect((await join).keys.shared.bytes, o.keys.shared.bytes);
    }
  });
}
