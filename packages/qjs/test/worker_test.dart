import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:qjs/qjs.dart';
import 'package:test/test.dart';

import 'support/apart.dart';

const ext = r'''
var calls = 0;
var extension = {
  name: 'demo',
  hello: function (who) { calls++; return 'hi ' + who + ' from ' + this.name; },
  sum: async function (a, b) {
    var x = await __qjs.op('echo', [a]);
    var y = await __qjs.op('echo', [b]);
    return x + y;
  },
  slow: async function (ms, v) { await __qjs.op('sleep', [ms]); return v; },
  hostFails: async function () {
    try { await __qjs.op('boom', []); } catch (e) { return 'caught ' + e.message; }
  },
  spin: function () { for (;;) {} },
  spinLater: async function () { await __qjs.op('sleep', [20]); for (;;) {} },
  jobSpin: function () { Promise.resolve().then(function () { for (;;) {} }); },
  escape: function () { for (;;) new Promise(function () { for (;;) {} }); },
  hog: function () { var a = []; for (;;) a.push(new Array(100000).fill(1.5)); },
  cyclic: function () { var o = {}; o.self = o; return o; },
  throws: async function () { await null; throw new RangeError('bad page'); },
  count: function () { return calls; },
  many: function (n) { var a = []; for (var i = 0; i < n; i++) a.push({ id: 'ñ' + i }); return { '"}': a }; },
  talk: function () { __qjs.log('one', 2, {}); return true; },
  coded: async function () { var e = new Error('sign in first'); e.code = 'login'; throw e; },
  hostCode: async function () { try { await __qjs.op('locked', []); } catch (e) { return [e.code, e.message]; } },
  local: async function (x) { return [await __qjs.op('double', [x]), await __qjs.op('echo', ['main'])]; },
  localFails: async function () { try { await __qjs.op('localBoom', []); } catch (e) { return [e.code, e.message]; } },
  setupRan: function () { return typeof fromSetup; },
  typed: async function (local) {
    var u = new Uint8Array([0, 1, 127, 128, 255]);
    var big = new Uint8Array(20000);
    for (var i = 0; i < big.length; i++) big[i] = i & 255;
    var plain = { nested: [u.subarray(1, 3)], n: [1, 2] };
    var kinds = await __qjs.op(local ? 'localKinds' : 'kinds', [u, plain, big.buffer, 'text']);
    var back = await __qjs.op(local ? 'localTyped' : 'typed', [[9, 8, 7]]);
    return [kinds, back instanceof Uint8Array, Array.from(back), plain.nested[0] instanceof Uint8Array];
  },
  raw: async function (op, arg) {
    try {
      var v = await __qjs.op(op, [arg]);
      return [typeof v, Array.isArray(v), v];
    } catch (e) { return ['error', e.code, e.message]; }
  },
};
''';

Future<Object?> host(String op, List<Object?> args) async {
  switch (op) {
    case 'echo':
      return args.first;
    case 'sleep':
      await Future.delayed(Duration(milliseconds: (args.first as num).toInt()));
      return null;
    case 'never':
      return Completer<Object?>().future;
    case 'text' || 'bytes' || 'json':
      return answer(op, args.first);
    case 'locked':
      throw JsHostError('login', 'needs an account');
    case 'kinds':
      return describe(args);
    case 'typed':
      return JsUint8Array(Uint8List.fromList((args.first as List).cast()));
    default:
      throw StateError('no such op: $op');
  }
}

void main() {
  keepTimerWaiting();
  test('threads that run scripts have a lower priority where only workers run, and nowhere else', () async {
    Future<List<Object?>> levels(JsHome home) async {
      final w = await JsWorker.spawn(ext, home: home);
      addTearDown(w.dispose);
      return [for (var i = 0; i < 5; i++) ((await w.call('extension.raw', ['localNice', null])) as List)[2]];
    }

    final own = nice(0, 0);
    // One that is lower already stays there.
    expect(await levels(await Apart.open()), List.filled(5, own < 5 ? 5 : own));
    expect(await levels(const JsHere(DoubleHost.create)), List.filled(5, own));
    expect(nice(0, 0), own);
  }, testOn: 'linux');

  group('beside the caller', () => workers(() async => const JsHere(DoubleHost.create)));
  group('in a heap of their own', () => workers(Apart.open));

  test('a worker that dies before it answers fails its start', () async {
    await expectLater(JsWorker.spawn('1', home: const JsHere(_broken)).timeout(const Duration(seconds: 10)),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('stopped unexpectedly'))));
  });

  test('a worker that starts after its home was given up ends', () async {
    final home = _Silent();
    await expectLater(JsWorker.spawn('1', home: home), throwsA(isA<JsHomeLost>()));
    await home.ended.future.timeout(const Duration(seconds: 10));
  });
}

JsLocalHost _broken(Object? config) => throw StateError('no host');

/// Starts the worker but never says so.
class _Silent implements JsHome {
  final ended = Completer<void>();
  @override
  Future<void> start(List<Object?> boot, SendPort exit) async {
    final gone = ReceivePort();
    gone.listen((_) {
      gone.close();
      exit.send(null);
      ended.complete();
    });
    await const JsHere().start(boot, gone.sendPort);
    throw const JsHomeLost();
  }
}

void workers(Future<JsHome> Function() open) {
  late JsHome home;
  late JsWorker w;
  setUpAll(() async => home = await open());
  final logs = <String>[];
  setUp(() async {
    logs.clear();
    w = await JsWorker.spawn(ext,
        name: 'demo.js', home: home, host: host, onLog: logs.add, limits: const JsLimits(memory: 32 << 20, slice: Duration(milliseconds: 400)));
  });
  tearDown(() => w.dispose());

  Matcher fails(JsStatus s, [String? text]) => throwsA(isA<JsException>()
      .having((e) => e.status, 'status', s)
      .having((e) => e.message, 'message', text == null ? anything : contains(text)));

  test('calls, this, async and host ops', () async {
    expect(await w.call('extension.hello', ['you']), 'hi you from demo');
    expect(await w.call('extension.sum', [2, 40]), 42);
    expect(await w.call('extension.hostFails'), 'caught no such op: boom');
    expect(await w.eval('1 + 1'), 2);
    expect(await w.memoryUsed(), greaterThan(0));
  });

  test('overlapping calls each get their own answer', () async {
    final r = await Future.wait([
      w.call('extension.slow', [60, 'a']),
      w.call('extension.slow', [10, 'b']),
      w.call('extension.sum', [1, 2]),
      w.call('extension.slow', [30, 'c']),
    ]);
    expect(r, ['a', 'b', 3, 'c']);
  });

  test('script errors stay errors and keep the engine', () async {
    await w.call('extension.hello', ['x']);
    await expectLater(w.call('extension.throws'), fails(JsStatus.error, 'RangeError: bad page'));
    await expectLater(w.call('extension.nope'), fails(JsStatus.error, 'extension.nope is not a function'));
    await expectLater(w.call('extension.cyclic'), fails(JsStatus.error, 'circular'));
    expect(await w.call('extension.count'), 1);
  });

  test('a runaway call restarts the engine and fails the calls in flight', () async {
    await w.call('extension.hello', ['x']);
    final waiting = expectLater(w.call('extension.slow', [300, 'late']), fails(JsStatus.timeout));
    final sw = Stopwatch()..start();
    await expectLater(w.call('extension.spin'), fails(JsStatus.timeout));
    expect(sw.elapsedMilliseconds, lessThan(1000));
    await waiting;
    expect(await w.call('extension.count'), 0, reason: 'fresh engine');
    expect(await w.call('extension.hello', ['again']), 'hi again from demo');
  });

  test('a runaway after an await is caught too', () async {
    await expectLater(w.call('extension.spinLater'), fails(JsStatus.timeout));
    expect(await w.call('extension.sum', [1, 1]), 2);
  });

  test('running out of memory', () async {
    await expectLater(w.call('extension.hog'), fails(JsStatus.outOfMemory));
    expect(await w.call('extension.sum', [1, 1]), 2);
  });

  test('stop interrupts a running script and abandons waiting ones', () async {
    final long = await JsWorker.spawn(ext, home: home, host: host, limits: const JsLimits(slice: Duration(seconds: 30)));
    addTearDown(long.dispose);
    final spinning = long.call('extension.spin');
    await Future.delayed(const Duration(milliseconds: 200));
    final sw = Stopwatch()..start();
    long.stop();
    await expectLater(spinning, fails(JsStatus.stopped));
    expect(sw.elapsedMilliseconds, lessThan(200));
    expect(await long.call('extension.sum', [1, 2]), 3);
    final never = long.eval('__qjs.op("never", []).then(function () { globalThis.late = 1; }); 0');
    expect(await never, 0);
    final waiting = expectLater(long.call('extension.slow', [5000, 'x']), fails(JsStatus.stopped));
    await Future.delayed(const Duration(milliseconds: 20));
    long.stop();
    await waiting;
    expect(await long.call('extension.hello', ['after stop']), 'hi after stop from demo');
  });

  test('stop ends a script that turns interrupts into values', () async {
    // A promise executor once swallowed the interrupt, so this ran until the app quit.
    final long = await JsWorker.spawn(ext, home: home, host: host, limits: const JsLimits(slice: Duration(seconds: 30)));
    addTearDown(long.dispose);
    final spinning = expectLater(long.call('extension.escape'), fails(JsStatus.stopped));
    await Future.delayed(const Duration(milliseconds: 200));
    final sw = Stopwatch()..start();
    long.stop();
    await spinning;
    expect(sw.elapsedMilliseconds, lessThan(1000));
    expect(await long.call('extension.hello', ['after']), 'hi after from demo');
    await expectLater(w.call('extension.escape'), fails(JsStatus.timeout));
  });

  test('the calling isolate stays responsive while a script spins', () async {
    // A caller blocked by the script would miss its whole 2 s slice, far from the pauses a busy
    // machine causes on its own.
    final long = await JsWorker.spawn(ext, home: home, host: host, limits: const JsLimits(slice: Duration(seconds: 2)));
    addTearDown(long.dispose);
    var worst = 0, last = DateTime.now();
    final t = Timer.periodic(const Duration(milliseconds: 10), (_) {
      final now = DateTime.now();
      worst = now.difference(last).inMilliseconds > worst ? now.difference(last).inMilliseconds : worst;
      last = now;
    });
    await expectLater(long.call('extension.spin'), fails(JsStatus.timeout));
    t.cancel();
    expect(worst, lessThan(1000));
  });

  test('a stop while the engine restarts is answered once it is up', () async {
    // The setup script makes every (re)load take a while, and a promise job's runaway starts the
    // restart, as a stop landing in the reload once killed the worker from there.
    final slow = await JsWorker.spawn(ext,
        home: home,
        host: host,
        setup: [('slow-setup.js', 'var t0 = Date.now(); while (Date.now() - t0 < 400) {}')],
        limits: const JsLimits(slice: Duration(seconds: 1)));
    addTearDown(slow.dispose);
    final waiting = expectLater(slow.call('extension.slow', [10000, 'x']), fails(JsStatus.timeout));
    await expectLater(slow.call('extension.jobSpin'), fails(JsStatus.timeout));
    await waiting; // both failed by the reset, sent just before the reload
    await Future.delayed(const Duration(milliseconds: 150));
    slow.stop();
    expect(await slow.call('extension.hello', ['after']), 'hi after from demo');
    expect(slow.closed, isFalse);
  });

  test('logs and call timeouts', () async {
    expect(await w.call('extension.talk'), true);
    await Future.delayed(Duration.zero);
    expect(logs, ['one 2 [object Object]']);
    await expectLater(w.call('extension.slow', [500, 'x'], const Duration(milliseconds: 50)), fails(JsStatus.timeout));
  });

  test('error codes both ways', () async {
    await expectLater(w.call('extension.coded'), throwsA(isA<JsException>().having((e) => e.code, 'code', 'login')));
    expect(await w.call('extension.hostCode'), ['login', 'needs an account']);
  });

  test('a local host answers inside the worker, the rest goes to the main host', () async {
    final posted = <Object?>[];
    final l = await JsWorker.spawn(ext,
        host: host,
        home: home,
        localConfig: 3,
        setup: [('setup.js', 'var fromSetup = 1;')],
        onLocalMessage: posted.add);
    addTearDown(l.dispose);
    expect(await l.call('extension.local', [7]), [21, 'main']);
    expect(posted, [{'doubled': 21}]);
    expect(await l.call('extension.localFails'), ['nope', 'local failure']);
    expect(await l.call('extension.setupRan'), 'number');
    l.stop();
    expect(await l.call('extension.setupRan'), 'number', reason: 'setup runs again after a restart');
    expect(await w.call('extension.setupRan'), 'undefined');
  });

  test('strings, bytes and JSON text cross without being wrapped', () async {
    final l = await JsWorker.spawn(ext, home: home, host: host);
    addTearDown(l.dispose);
    const odd = 'é あ 😀 "q" \\ \u0000 </script>\n';
    // Plain names go to the main isolate's host, local ones are answered inside the worker.
    for (final local in [false, true]) {
      String op(String name) => local ? 'local${name[0].toUpperCase()}${name.substring(1)}' : name;
      expect(await l.call('extension.raw', [op('text'), odd]), ['string', false, odd]);
      expect(await l.call('extension.raw', [op('text'), '']), ['string', false, '']);
      expect(await l.call('extension.raw', [op('bytes'), [0, 255, 7]]), ['object', true, [0, 255, 7]]);
      expect(await l.call('extension.raw', [op('bytes'), []]), ['object', true, []]);
      expect(await l.call('extension.raw', [op('json'), '{"a":[1,"é"]}']), ['object', false, {'a': [1, 'é']}]);
      final bad = await l.call('extension.raw', [op('json'), '<html>']) as List;
      expect(bad.take(2), ['error', 'badJson']);
      expect(bad[2], startsWith('Not JSON: '));
    }
  });

  test('typed arrays reach the host as bytes, and come back as typed arrays when asked', () async {
    final l = await JsWorker.spawn(ext, home: home, host: host);
    addTearDown(l.dispose);
    for (final local in [false, true]) {
      expect(await l.call('extension.typed', [local]), [
        [
          ['bytes', 0, 1, 127, 128, 255],
          {'nested': [['bytes', 1, 127]], 'n': [1, 2]},
          ['bytes', 20000, 300 & 255],
          'text',
        ],
        true,
        [9, 8, 7],
        true,
      ]);
    }
  });

  test('a long answer goes as text to who reads those, a short one or an error never', () async {
    final read = <String>[];
    final r = await JsWorker.spawn(ext, home: home, host: host, readLong: (json) async {
      read.add(json);
      if (json.contains('"ñ2999"')) throw const FormatException('unreadable');
      return ['read', (jsonDecode(json) as Map)['"}'].length];
    });
    addTearDown(r.dispose);
    expect(await r.call('extension.many', [2]), {'"}': [{'id': 'ñ0'}, {'id': 'ñ1'}]});
    await expectLater(r.call('extension.throws'), fails(JsStatus.error, 'bad page'));
    expect(read, isEmpty);
    expect(await r.call('extension.many', [2000]), ['read', 2000]);
    await expectLater(r.call('extension.many', [3000]), throwsFormatException);
    expect(await r.call('extension.sum', [1, 2]), 3);
    expect((await w.call('extension.many', [2000]) as Map)['"}'], hasLength(2000), reason: 'without a reader it comes as it is');
  });

  test('code given in UTF-8 runs whole, also after a restart', () async {
    final u = await JsWorker.spawnUtf8(utf8.encode('globalThis.says = () => "夜 ñ 🌙"; globalThis.hang = () => { for (;;) {} };'),
        home: home, limits: const JsLimits(slice: Duration(milliseconds: 100)));
    addTearDown(u.dispose);
    expect(await u.call('says'), '夜 ñ 🌙');
    await expectLater(u.call('hang'), fails(JsStatus.timeout));
    expect(await u.call('says'), '夜 ñ 🌙');
  });

  test('a script that fails to load', () async {
    await expectLater(JsWorker.spawn('var x = ;', name: 'broken.js', home: home), fails(JsStatus.error, 'SyntaxError'));
    await expectLater(JsWorker.spawn('for (;;) {}', home: home, limits: const JsLimits(slice: Duration(milliseconds: 100))), fails(JsStatus.timeout));
  });

  test('dispose fails what is still waiting', () async {
    final pending = expectLater(w.call('extension.slow', [5000, 'x']), fails(JsStatus.stopped));
    await w.dispose();
    await pending;
    expect(w.closed, isTrue);
  });
}
