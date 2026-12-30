import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/sync_extensions.dart';

import 'support/device.dart';

typedef Phone = ({Device d, FakeExtensions x, ExtensionSync job});

Future<Phone> phone() async {
  final x = FakeExtensions(), d = await Device.make(more: [x]);
  return (d: d, x: x, job: ExtensionSync(d.sync, x));
}

Future<void> from(Phone a, Phone b, {bool joining = false}) async {
  await a.d.from(b.d, joining: joining);
  await a.job.run();
}

void main() {
  test('an install is followed with its setup, and the other device hears nothing new', () async {
    final a = await phone(), b = await phone();
    a.x.change(() => a.x.repos['https://r'] = {'name': 'R'});
    a.x.install('e', 'colour');
    await from(b, a);
    expect(b.x.repos.keys, ['https://r']);
    expect(b.x.extensions['e'], {'name': 'The e', 'append': 'colour'});
    await from(a, b);
    expect([a.x.done, a.x.extensions['e']!['append']], [<String>[], 'colour']);
  });

  test('one half installed is not taken for a change of the user\'s', () async {
    final a = await phone(), b = await phone(), slow = Completer<void>();
    a.x.install('e', 'colour');
    b.x.slow = slow.future;
    await b.d.from(a.d);
    final running = b.job.run();
    while (!b.x.has('e')) {
      await later();
    }
    await b.d.sync.note();
    await later();
    await a.d.from(b.d);
    await a.job.run();
    expect(a.x.extensions['e']!['append'], 'colour');
    slow.complete();
    await running;
    await from(a, b);
    expect([a.x.extensions['e']!['append'], b.x.extensions['e']!['append']], ['colour', 'colour']);
  });

  test('uninstalled by the user right after it came, it goes everywhere', () async {
    final a = await phone(), b = await phone();
    a.x.install('e');
    await b.d.from(a.d);
    final w = (await b.d.sync.waiting(b.x)).single;
    await b.d.sync.followThing(b.x, w, () async {
      final why = await b.x.follow(w, const {});
      b.x.onSave = () => b.x.remove('e');
      return why;
    });
    await later();
    await from(a, b);
    expect([a.x.extensions, b.x.extensions], [isEmpty, isEmpty]);
  });

  test('changes come and go while an install waits on its site', () async {
    final a = await phone(), b = await phone(), slow = Completer<void>();
    a.x.install('e');
    b.x.slow = slow.future;
    await b.d.from(a.d);
    final running = b.job.run();
    a.d.shelf.add(title('x'));
    await b.d.from(a.d);
    expect(b.d.shelf.entries.keys, ['site:x']);
    expect(b.job.installing, (1, 1));
    slow.complete();
    await running;
    expect(b.job.installing, isNull);
  });

  test('one that can\'t be installed is listed with why, stays installed elsewhere, and is tried again when asked', () async {
    final a = await phone(), b = await phone();
    a.x.install('e');
    b.x.broken['e'] = 'The repo is down';
    await from(b, a);
    expect([for (final n in b.job.notHere) (n.name, n.why)], [('The e', 'The repo is down')]);
    await from(b, a);
    expect(b.x.reads, 1, reason: 'not asked again with every change');
    await from(a, b);
    expect(a.x.has('e'), isTrue);
    b.x.broken.clear();
    await b.job.run(retry: true);
    expect([b.x.has('e'), b.job.notHere], [true, isEmpty]);
  });

  test('uninstalled elsewhere goes, except where signed in: there it asks', () async {
    final a = await phone(), b = await phone();
    a.x
      ..install('e')
      ..install('f');
    await from(b, a);
    b.x.signedInTo.add('e');
    a.x
      ..remove('e')
      ..remove('f');
    await from(b, a);
    expect([b.x.extensions.keys, [for (final x in b.job.asks) x.name]], [['e'], ['The e']]);
    await b.job.answer('e', uninstall: true);
    expect([b.x.extensions, b.job.asks], [isEmpty, isEmpty]);
  });

  test('kept, it comes back on the others', () async {
    final a = await phone(), b = await phone();
    a.x.install('e');
    await from(b, a);
    b.x.signedInTo.add('e');
    a.x.remove('e');
    await from(b, a);
    await later();
    await b.job.answer('e', uninstall: false);
    expect([b.x.extensions.keys, b.job.asks], [['e'], isEmpty]);
    await from(a, b);
    expect(a.x.extensions.keys, ['e']);
  });

  test('sync stopped while one installs: nothing more is installed', () async {
    final a = await phone(), b = await phone(), slow = Completer<void>();
    a.x
      ..install('e')
      ..install('f');
    b.x.slow = slow.future;
    await b.d.from(a.d);
    final running = b.job.run();
    while (!b.x.has('e')) {
      await later();
    }
    b.job.stop();
    await b.d.sync.stop();
    slow.complete();
    await running;
    await later();
    expect(b.x.done, ['+e']);
  });
}
