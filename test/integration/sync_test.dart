import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/linking.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/relays.dart';
import 'package:hon/core/sync.dart';
import 'package:hon/core/sync_keys.dart';
import 'package:hon/core/work.dart';
import 'package:hon/extensions/synced.dart';

import '../support/device.dart' show ch, title;
import '../support/fake_relay.dart';
import '../support/fake_site.dart';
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

  group('extensions', () {
    const id = FakeSite.extensionId;
    late FakeSite site;
    setUp(() async => site = await FakeSite.start()
      ..signer = List.generate(32, (i) => i + 1)
      ..signsIn = true);

    /// Two devices, the first with the extension set up and signed in to.
    Future<(Harness, App, App)> two() async {
      final h = await Harness.start(on: site);
      final pc = await h.open(), phone = await (await Harness.start(on: site)).open();
      for (final a in [pc, phone]) {
        a.settings.set('sync.relays', relay.url);
      }
      await h.install(pc);
      pc.extensions
        ..setSettings(id, {'size': 'large'})
        ..setAppend(id, 'colour');
      await pc.extensions.setSecret(id, 'pass', 'hunter22');
      return (h, pc, phone);
    }

    Future<void> until20(App a, bool Function() test) => until(Listenable.merge([a.extensions, a.sync]), test, within: const Duration(seconds: 20));

    test('one installed on a device appears on the other, set up, and opens a title there, with no sign-in', () async {
      final (_, pc, phone) = await two();
      pc.settings.rules = [BlRule(pattern: 'rain')];
      await link(pc, phone);
      await until20(phone, () => phone.extensions.installed[id]?.append == 'colour');
      expect(phone.extensions.installed[id]!.settings, {'size': 'large'});
      expect(phone.extensions.repos.single.keys, pc.extensions.repos.single.keys);
      expect(phone.extensions.hasSecret(id, 'pass'), isFalse);
      expect([for (final r in phone.settings.rules) r.pattern], ['rain']);
      final src = phone.sources[id]!;
      expect((await src.detail(Gallery(source: id, id: '1', title: '', kind: 'series'))).chapters, hasLength(3));
      final said = utf8.decode(gzip.decode((await Sync(pc.shelf, pc.history, [SyncedExtensionsOf(pc.extensions, pc.settings)]).changes()).bytes));
      expect(said, contains(id));
      expect(said, isNot(contains('hunter22')));
      expect(said, isNot(contains('"pass"')));
    });

    test('a repo that is not signed with the keys it came with installs nothing', () async {
      final (_, pc, phone) = await two();
      site.signer = List.generate(32, (i) => 99 - i);
      await link(pc, phone);
      await until20(phone, () => phone.sync.extensions.notHere.isNotEmpty);
      expect(phone.sync.extensions.notHere.single.name, FakeSite.extensionName);
      expect(phone.extensions.installed, isEmpty);
      expect(pc.extensions.installed.keys, [id]);
    });

    test('a repo that is down is tried again', () async {
      final (_, pc, phone) = await two();
      site.failing['/repo/'] = 500;
      await link(pc, phone);
      await until20(phone, () => phone.sync.extensions.notHere.isNotEmpty);
      site.failing.clear();
      await phone.sync.extensions.run(retry: true);
      expect(phone.extensions.installed.keys, [id]);
      expect(phone.sync.extensions.notHere, isEmpty);
    });

    test('uninstalled on one, it goes from the other, or asks there when signed in', () async {
      final (h, pc, phone) = await two();
      await link(pc, phone);
      await until20(phone, () => phone.extensions.installed[id]?.append == 'colour');
      await phone.extensions.uninstall(id);
      await until20(pc, () => pc.sync.extensions.asks.isNotEmpty);
      expect(pc.extensions.installed.keys, [id]);
      await pc.sync.extensions.answer(id, uninstall: true);
      expect(pc.extensions.installed, isEmpty);
      await h.install(pc);
      await until20(phone, () => phone.extensions.installed.containsKey(id));
      await pc.extensions.uninstall(id);
      await until20(phone, () => phone.extensions.installed.isEmpty);
      expect(phone.sync.extensions.asks, isEmpty);
    });

    test('switched off on a device, nothing of them comes or goes there', () async {
      final (_, pc, phone) = await two();
      phone.settings.set('sync.extensions', false);
      pc.shelf.add(title('x'));
      await link(pc, phone);
      await has(phone, 'site:x');
      await phone.sync.extensions.run();
      expect(phone.extensions.installed, isEmpty);
      phone.settings.set('sync.extensions', true);
      await until20(phone, () => phone.extensions.installed.containsKey(id));
      expect(pc.extensions.installed.keys, [id]);
    });
  });
}
