import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/linking.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/work.dart';

import 'support/fake_relay.dart';

void main() {
  late FakeRelay relay;
  setUp(() async => relay = await FakeRelay.start());
  tearDown(() => relay.close());

  Room rooms(SyncKey key, void Function(Left) onNotice, {void Function()? onReady}) => Room(key, onReady: onReady, relays: [relay.url], connect: (u) => WebSocket.connect('$u'), onNotice: onNotice);
  LinkOffer offer() {
    final o = LinkOffer(rooms, name: 'PC', keys: SyncKeys(SyncKey.random(), DeviceKey.random()));
    addTearDown(o.close);
    return o;
  }

  Matcher fails(LinkProblem p) => throwsA(isA<LinkFailed>().having((e) => e.problem, 'problem', p));

  test('the code brings the lasting key over once Link is tapped', () async {
    final o = offer();
    final join = joinWith(LinkCode.parse(o.code.shown)!, rooms, name: 'Phone', stop: Stop());
    final guest = await o.guest;
    expect(guest.name, 'Phone');
    expect([for (final e in relay.sent) (e['tags'] as List).last[0]], ['expiration']);
    await o.accept();
    final got = await join;
    expect(got.keys.shared.bytes, o.keys.shared.bytes);
    expect(got.host, (name: 'PC', public: o.keys.device.public));
    expect(got.keys.device.public, guest.public);
    expect(got.keys.device.public, isNot(o.keys.device.public));
  });

  test('Cancel tells the other device, and gives it nothing', () async {
    final o = offer();
    final join = expectLater(joinWith(o.code, rooms, name: 'Phone', stop: Stop()), fails(LinkProblem.refused));
    await o.guest;
    await o.refuse();
    await join;
  });

  test('a second device with the same code gets nothing', () async {
    final o = offer();
    final first = joinWith(o.code, rooms, name: 'Phone', stop: Stop());
    expect((await o.guest).name, 'Phone');
    final second = expectLater(joinWith(o.code, rooms, name: 'Stranger', stop: Stop()), fails(LinkProblem.used));
    while (relay.sent.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect((await o.accept()).name, 'Phone');
    expect((await first).keys.shared.bytes, o.keys.shared.bytes);
    await second;
  });

  test('who saw the code can read the answer but not the lasting key in it', () async {
    final o = offer();
    final seen = <Left>[];
    final spy = rooms(await o.code.key(), seen.add)..open();
    addTearDown(spy.close);
    final join = joinWith(o.code, rooms, name: 'Phone', stop: Stop());
    await o.guest;
    await o.accept();
    await join;
    while (seen.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final answer = jsonDecode(utf8.decode(seen.last.data)) as Map;
    final key = base64.decode(answer['key'] as String);
    expect((await o.code.key()).open(key, 'link/key'), isNull);
    expect(DeviceKey.random().shared(answer['public'] as String).open(key, 'link/key'), isNull);
  });

  test('stopped while it waits for the answer, it ends at once', () async {
    final o = offer();
    final stop = Stop();
    final join = expectLater(joinWith(o.code, rooms, name: 'Phone', stop: stop), throwsA(isA<Stopped>()));
    await o.guest;
    stop.stop();
    await join;
  });

  test('closed before anyone came', () async {
    final o = offer();
    final guest = expectLater(o.guest, throwsA(isA<Stopped>()));
    o.close();
    await guest;
  });
}
