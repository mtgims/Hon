import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/sync_link.dart';

import 'support/device.dart';
import 'support/fake_relay.dart';

const quick = (quiet: Duration(milliseconds: 100), most: Duration(seconds: 1), echo: Duration(milliseconds: 300), again: Duration(milliseconds: 200), first: Duration(seconds: 2));

Future<void> until(FutureOr<bool> Function() test, {String? reason, Duration within = const Duration(seconds: 15)}) async {
  final end = DateTime.now().add(within);
  while (!await test()) {
    if (DateTime.now().isAfter(end)) fail(reason ?? 'it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

void main() {
  late FakeRelay relay;
  late List<FakeRelay> relays;
  late Directory dir;
  setUp(() async {
    relays = [relay = await FakeRelay.start()];
    dir = await Directory.systemTemp.createTemp('hon-link');
  });
  tearDown(() async {
    await relay.close();
    await dir.delete(recursive: true);
  });

  Room rooms(SyncKey key, void Function(Left) onNotice, {void Function()? onReady}) =>
      Room(key, relays: [for (final r in relays) r.url], connect: (u) => WebSocket.connect('$u'), onNotice: onNotice, onReady: onReady, again: const Duration(milliseconds: 200));

  final shared = SyncKey.random();
  final x = title('x'), y = title('y');

  /// [d], linked. Its keys as [onKeys] last gave them are in the list.
  Future<(SyncLink, List<SyncKeys?>)> link(Device d, String name, {SyncKeys? keys, bool joining = false, Future<void> Function()? beforeJoin}) async {
    final given = <SyncKeys?>[keys ?? SyncKeys(shared, DeviceKey.random())];
    final l = SyncLink(sync: d.sync, file: JsonFile('${dir.path}/$name.json'), keys: given.first!, name: name, rooms: rooms, times: quick, beforeJoin: beforeJoin,
        onKeys: (k) async => given.add(k));
    addTearDown(() async {
      l.close();
      await l.file.flush();
    });
    await l.open(joining: joining);
    return (l, given);
  }

  Future<void> same(List<Device> all) => until(() async => {for (final d in all) await d.state()}.length == 1, reason: 'they never got the same');

  test('what changes on one device is on the other shortly after, both ways', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    await link(a, 'A');
    await link(b, 'B');
    await until(() => b.shelf.entries.containsKey('site:x'));
    b.history.record(ch(x, 1), 7);
    await until(() => a.at(ch(x, 1))?.page == 7);
    b.shelf.add(y);
    a.shelf.remove('site:x');
    await same([a, b]);
    expect(a.shelf.entries.keys, ['site:y']);
  });

  test('a device just linked is getting its library until it’s here, and silent if it sends nothing', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    final keysA = SyncKeys(shared, DeviceKey.random());
    final (l, _) = await link(b, 'B');
    l.meet((public: keysA.device.public, name: 'A'));
    LinkedDevice seen() => l.devices.single;
    expect((seen().getting, seen().at), (true, null));
    await until(() => !seen().getting);
    expect(seen().at, isNull);

    l.meet((public: keysA.device.public, name: 'A'));
    final early = <bool>[];
    l.addListener(() {
      if (!b.shelf.entries.containsKey('site:x')) early.add(seen().getting);
    });
    await link(a, 'A', keys: keysA);
    await until(() => b.shelf.entries.containsKey('site:x') && !seen().getting);
    expect(seen().at, isNotNull);
    expect(early, everyElement(isTrue));
  });

  test('a device that was off gets what it missed, from one that closed since', () async {
    final a = await Device.make(), b = await Device.make();
    final keysB = SyncKeys(shared, DeviceKey.random());
    a.shelf.add(x);
    final (la, _) = await link(a, 'A');
    final (lb, _) = await link(b, 'B', keys: keysB);
    await until(() => b.shelf.entries.isNotEmpty);
    await lb.now();
    lb.close();
    await lb.file.flush();
    a.shelf.add(y);
    a.history.record(ch(y, 2), 4);
    await until(() async => la.leftAt != null && relay.sent.isNotEmpty);
    await la.now();
    la.close();
    final sent = relay.sent.length;
    await link(b, 'B', keys: keysB);
    await until(() => b.at(ch(y, 2))?.page == 4);
    expect(relay.sent.length - sent, lessThan(4), reason: 'it leaves what changed, not everything again');
  });

  test('updated from a Hon that carried less, a device gets what it was sent back then', () async {
    final a = await Device.make(), b = await Device.make(), keysB = SyncKeys(shared, DeviceKey.random());
    a.shelf.add(x);
    a.settings.rules = [BlRule(pattern: 'rain')];
    final (la, _) = await link(a, 'A');
    final (lb, _) = await link(b, 'B', keys: keysB);
    await until(() => b.settings.rules.isNotEmpty);
    await lb.now();
    lb.close();
    // As the old one left it: told, and nothing kept of it.
    await lb.file.flush();
    final old = File('${dir.path}/B.json'), j = jsonDecode(old.readAsStringSync()) as Map;
    expect(j.remove('carries'), isNotNull);
    old.writeAsStringSync(jsonEncode(j));
    final updated = await Device.make();
    updated.shelf.add(x);
    await la.now();
    await link(updated, 'B', keys: keysB);
    await until(() => updated.settings.rules.isNotEmpty);
    expect([for (final d in [a, updated]) [for (final r in d.settings.rules) r.pattern]], [['rain'], ['rain']]);
  });

  test('a new device keeps its own, removes nothing, and is asked for a copy first', () async {
    final a = await Device.make(), b = await Device.make(on: false);
    a.shelf.add(x);
    a.shelf.remove('site:x');
    a.shelf.add(y);
    b.shelf.add(x);
    await link(a, 'A');
    var copies = 0;
    await link(b, 'B', joining: true, beforeJoin: () async {
      copies++;
      expect(b.shelf.entries.keys, ['site:x']);
    });
    await until(() => a.shelf.entries.length == 2);
    await same([a, b]);
    expect(copies, 1);
  });

  test('a new device leaves nothing before it has what the others have', () async {
    final b = await Device.make(on: false);
    b.shelf.add(x);
    final (lb, _) = await link(b, 'B', joining: true);
    await until(() => relay.connections > 0);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(relay.sent, isEmpty);
    expect(lb.leftAt, isNull);
  });

  test('a big library goes in pieces and arrives whole', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 3000; i++) Gallery(source: 'site', id: '$i', title: SyncKey.random().relay.public, kind: 'series')]);
    await link(a, 'A');
    await link(b, 'B');
    await until(() => b.shelf.entries.length == 3000, within: const Duration(seconds: 40));
    expect(relay.sent.length, greaterThan(3));
  }, timeout: const Timeout(Duration(minutes: 1)));

  for (final changed in [false, true]) {
    test('relays that take the place of all the old ones get everything${changed ? ', not only what changed since' : ''}', () async {
      final a = await Device.make(), b = await Device.make();
      a.shelf.add(x);
      final (la, _) = await link(a, 'A');
      await until(() => la.leftAt != null);
      await la.now();
      final next = await FakeRelay.start();
      addTearDown(next.close);
      relays = [next];
      la.enter();
      if (changed) a.shelf.add(y);
      await until(() => next.events.length > 1);
      await relay.close();
      await link(b, 'B', joining: true);
      await until(() => b.shelf.entries.length == (changed ? 2 : 1));
    });
  }

  test('a relay that has everything still in use, nothing is left again for a new one, also after a restart', () async {
    final a = await Device.make(), keys = SyncKeys(shared, DeviceKey.random());
    a.shelf.add(x);
    final (la, _) = await link(a, 'A', keys: keys);
    await until(() => la.leftAt != null);
    await la.now();
    final next = await FakeRelay.start();
    addTearDown(next.close);
    relays = [next, relay];
    final sent = relay.sent.length;
    la.enter();
    await until(() => next.connections == 1 && relay.connections == 2);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    la.close();
    await la.file.flush();
    await link(a, 'A', keys: keys);
    await until(() => next.connections == 2 && relay.connections == 3);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect((relay.sent.length, next.sent.length), (sent, 0));
  });

  test('a piece every relay lost holds back all it belongs to', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    final (la, _) = await link(a, 'A');
    await until(() => la.leftAt != null);
    relay.events.removeWhere((_, e) => !(e['tags'] as List).any((t) => t[0] == 't' && t[1] == 'n'));
    final (lb, _) = await link(b, 'B');
    await until(() => lb.devices.isNotEmpty);
    expect(b.shelf.entries, isEmpty);
    expect(lb.failure, isNull);
  });

  test('changes that would take away much of the library wait for the user', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 40; i++) title('$i')]);
    await link(a, 'A');
    final (lb, _) = await link(b, 'B');
    await until(() => b.shelf.entries.length == 40);
    for (var i = 0; i < 30; i++) {
      a.shelf.remove('site:$i');
    }
    await until(() => lb.devices.single.removes != null);
    expect(lb.devices.single.removes, (titles: 30, rules: 0, extensions: 0));
    expect(b.shelf.entries, hasLength(40));
    lb.answer(lb.devices.single.public, remove: true);
    await until(() => b.shelf.entries.length == 10);
    expect(lb.devices.single.removes, isNull);
  });

  test('the user can keep the titles, and they come back on the other', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.addAll([for (var i = 0; i < 40; i++) title('$i')]);
    await link(a, 'A');
    final (lb, _) = await link(b, 'B');
    await until(() => b.shelf.entries.length == 40);
    for (var i = 0; i < 30; i++) {
      a.shelf.remove('site:$i');
    }
    a.shelf.add(x);
    await until(() => lb.devices.single.removes != null);
    lb.answer(lb.devices.single.public, remove: false);
    await until(() => a.shelf.entries.length == 41);
    await same([a, b]);
    expect(lb.devices.single.removes, isNull);
  });

  test('two devices with nothing new leave nothing', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    await link(a, 'A');
    await link(b, 'B');
    await same([a, b]);
    await Future<void>.delayed(const Duration(seconds: 1));
    final sent = relay.sent.length;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(relay.sent.length, sent);
  });

  test('an older copy of the database is read from the start again', () async {
    final a = await Device.make(), b = await Device.make(), older = await Device.make();
    final keysA = SyncKeys(shared, DeviceKey.random());
    a.shelf.addAll([x, y]);
    a.history.record(ch(x, 1), 3);
    final (la, _) = await link(a, 'A', keys: keysA);
    await link(b, 'B');
    await until(() => b.shelf.entries.length == 2);
    await la.now();
    la.close();
    await la.file.flush();
    older.shelf.add(title('z'));
    await link(older, 'A', keys: keysA);
    await until(() => b.shelf.entries.containsKey('site:z'));
    await same([older, b]);
  });

  test('a removed device gets nothing new, and the others go on', () async {
    final a = await Device.make(), b = await Device.make(), c = await Device.make();
    a.shelf.add(x);
    final (la, ka) = await link(a, 'A');
    final (_, kb) = await link(b, 'B');
    final (_, kc) = await link(c, 'C');
    await same([a, b, c]);
    await until(() => la.devices.length == 2);
    await la.remove(kc.first!.device.public);
    await until(() => kb.length > 1 && kc.length > 1);
    expect(kc.last, isNull);
    expect(kb.last!.shared.bytes, ka.last!.shared.bytes);
    expect(kb.last!.shared.bytes, isNot(shared.bytes));
    a.shelf.add(y);
    await until(() => b.shelf.entries.containsKey('site:y'));
    b.shelf.add(title('z'));
    await until(() => a.shelf.entries.containsKey('site:z'));
    expect(c.shelf.entries.keys, ['site:x']);
    expect([for (final d in la.devices) d.name], ['B']);
  });

  test('two devices that each say where to go on: it follows neither', () async {
    final a = await Device.make(), b = await Device.make(), c = await Device.make();
    final keysC = SyncKeys(shared, DeviceKey.random());
    a.shelf.add(x);
    final (lc, _) = await link(c, 'C', keys: keysC);
    final (la, ka) = await link(a, 'A');
    final (lb, kb) = await link(b, 'B');
    await until(() => la.devices.length == 2 && lb.devices.length == 2);
    lc.close();
    await lc.file.flush();
    final lateB = rooms(shared, (_) {})..open();
    addTearDown(lateB.close);
    await la.remove(kb.first!.device.public);
    await until(() => ka.length == 2);
    await lateB.leave('moved/${kb.first!.device.public}', Uint8List.fromList('{"v":1,"keys":{}}'.codeUnits), notice: true);
    final (again, given) = await link(c, 'C', keys: keysC);
    await until(() => again.failure is LinkLost);
    expect(given, hasLength(1));
  });

  test('with every relay down it says so, and goes on by itself once one is back', () async {
    final a = await Device.make(), b = await Device.make();
    final (la, _) = await link(a, 'A');
    await link(b, 'B');
    await until(() => la.devices.isNotEmpty);
    relay.refuses = 'blocked: closed for today';
    a.shelf.add(x);
    await until(() => la.failure is RelaysFailed);
    relay.refuses = null;
    await until(() => b.shelf.entries.containsKey('site:x'));
    await until(() => la.failure == null);
  });

  test('closed while it waits for a relay, nothing more is taken', () async {
    final a = await Device.make(), b = await Device.make();
    a.shelf.add(x);
    await link(a, 'A').then((l) => until(() => l.$1.leftAt != null));
    final (lb, _) = await link(b, 'B');
    lb.close();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(b.shelf.entries, isEmpty);
  });
}
