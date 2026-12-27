import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/linking.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/work.dart';

import '../support/device.dart' show ch, title;
import '../support/fake_relay.dart';
import '../support/harness.dart';

void main() {
  late FakeRelay relay;
  setUp(() async => relay = await FakeRelay.start());
  tearDown(() => relay.close());

  Future<(Harness, App)> device(String name) async {
    final h = await Harness.start(), a = await h.open();
    a.settings
      ..set('sync.name', name)
      ..set('sync.relays', relay.url);
    return (h, a);
  }

  Future<void> link(App a, App b) async {
    final o = a.sync.offer();
    addTearDown(o.close);
    final joined = b.sync.join(LinkCode.parse(o.code.shown)!, Stop());
    expect((await o.guest).name, b.sync.name);
    await a.sync.accept(o);
    expect(await joined, a.sync.name);
  }

  Future<void> has(App a, String key) => until(a.shelf, () => a.shelf.entries.containsKey(key), within: const Duration(seconds: 20));

  test('two devices linked by code have both libraries, and what was there before can be gone back to', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    pc.shelf.add(title('x'));
    phone.shelf.add(title('y'));
    pc.history.record(ch(title('x'), 1), 6);
    await link(pc, phone);
    await has(phone, 'site:x');
    await has(pc, 'site:y');
    await until(phone.history, () => phone.history.of(ch(title('x'), 1))?.page == 6, within: const Duration(seconds: 20));
    expect([pc.sync.devices.single.name, phone.sync.devices.single.name], ['Phone', 'PC']);
    expect([for (final e in await phone.backups.earlier()) e.titles], [1]);
    expect([pc.sync.problem, phone.sync.problem], [null, null]);
  });

  test('a title brings its larger cover along', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    pc.shelf.add(title('x')..cover = 'https://site/x-large.jpg');
    await link(pc, phone);
    await has(phone, 'site:x');
    expect(phone.shelf.entries['site:x']!.gallery.cover, 'https://site/x-large.jpg');
  });

  test('the keys are in the keyring only, and Stop syncing takes them out and keeps the library', () async {
    final (h, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    pc.shelf.add(title('x'));
    await link(pc, phone);
    await has(phone, 'site:x');
    await pc.flush();
    final key = pc.secrets['sync.keys'];
    expect(key, isNotEmpty);
    for (final f in h.dir.listSync(recursive: true).whereType<File>()) {
      final text = String.fromCharCodes(f.readAsBytesSync());
      for (final part in key.split('.')) {
        expect(text.contains(part), isFalse, reason: f.path);
      }
    }
    await phone.sync.stop();
    expect(phone.secrets['sync.keys'], isEmpty);
    expect(phone.sync.linked, isFalse);
    pc.shelf.add(title('y'));
    await pc.sync.now();
    expect(phone.shelf.entries.keys, ['site:x']);
  });

  test('without a keyring it syncs all the same, and says the link goes when Hon closes', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    pc.secrets.problem = 'no keyring is running';
    expect(pc.sync.unkept, isNull);
    await link(pc, phone);
    phone.shelf.add(title('x'));
    await has(pc, 'site:x');
    expect((pc.sync.problem, pc.sync.unkept), (null, 'no keyring is running'));
  });

  test('refused, neither device is linked', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    final o = pc.sync.offer();
    addTearDown(o.close);
    final joined = expectLater(phone.sync.join(o.code, Stop()), throwsA(isA<LinkFailed>()));
    await o.guest;
    await o.refuse();
    await joined;
    for (final a in [pc, phone]) {
      expect(a.sync.linked, isFalse);
      expect(a.secrets['sync.keys'], isEmpty);
    }
  });

  test('when no relay takes the answer, the device that showed the code is not left linked', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    final o = pc.sync.offer(), stop = Stop();
    addTearDown(o.close);
    final joined = expectLater(phone.sync.join(o.code, stop), throwsA(isA<Stopped>()));
    await o.guest;
    relay.refuses = 'blocked: closed for today';
    await expectLater(pc.sync.accept(o), throwsA(isA<RelaysFailed>()));
    expect(pc.sync.linked, isFalse);
    expect(pc.secrets['sync.keys'], isEmpty);
    stop.stop();
    await joined;
  });

  test('a new name reaches the other device', () async {
    final (_, pc) = await device('PC');
    final (_, phone) = await device('Phone');
    await link(pc, phone);
    await until(phone.sync, () => phone.sync.devices.singleOrNull?.at != null, within: const Duration(seconds: 20));
    pc.settings.set('sync.name', 'Desk');
    await until(phone.sync, () => phone.sync.devices.single.name == 'Desk', within: const Duration(seconds: 20));
  });
}
