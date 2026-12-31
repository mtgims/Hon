import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:qjs/qjs.dart';
import 'package:test/test.dart';

void main() {
  keepTimerWaiting();
  late JsEngine js;
  setUp(() => js = JsEngine(limits: const JsLimits(slice: Duration(milliseconds: 500))));
  tearDown(() => js.dispose());

  Matcher fails(JsStatus s) => throwsA(isA<JsException>().having((e) => e.status, 'status', s));

  test('version and values', () {
    expect(JsEngine.version, startsWith('0.18'));
    expect(js.eval('1 + 2'), 3);
    expect(js.eval('({a: [1, "x", null], b: true})'), {'a': [1, 'x', null], 'b': true});
    expect(js.eval('undefined'), null);
    expect(js.eval('"héllo ✓ 日本"'), 'héllo ✓ 日本');
    expect(js.eval('[1, 2, 3].at(-1) + Object.hasOwn({x: 1}, "x")'), 4);
  });

  test('errors carry message and stack', () {
    expect(
        () => js.eval('function f() { throw new TypeError("nope"); }\nf();', name: 'ext.js'),
        throwsA(isA<JsException>()
            .having((e) => e.status, 'status', JsStatus.error)
            .having((e) => e.message, 'message', allOf(contains('TypeError: nope'), contains('ext.js')))));
    expect(() => js.eval('{'), fails(JsStatus.error));
  });

  test('global functions take JSON arguments', () {
    js.eval('function add(a, b) { return {sum: a.n + b}; }');
    expect(js.call('add', [{'n': 2}, 3]), {'sum': 5});
    expect(() => js.call('missing', []), fails(JsStatus.error));
  });

  test('JSON text in native memory is read where it is, and must end in a 0 byte', () {
    js.eval('function got(tag, v) { return [tag, v]; }');
    Pointer<Uint8> native(String text, {bool ended = true}) {
      final b = utf8.encode(text);
      final p = calloc<Uint8>(b.length + 1);
      p.asTypedList(b.length).setAll(0, b);
      p[b.length] = ended ? 0 : 0x20;
      addTearDown(() => calloc.free(p));
      return p;
    }

    const text = '[{"t":"héllo","n":[1,null]}]';
    final len = utf8.encode(text).length;
    expect(js.callWithNativeJson('got', '["a"]', native(text), len), ['a', [{'t': 'héllo', 'n': [1, null]}]]);
    expect(() => js.callWithNativeJson('got', '["a"]', native(text, ended: false), len),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('0 byte'))));
    expect(() => js.callWithNativeJson('got', '["a"]', native('[1,'), 3), fails(JsStatus.error));
  });

  test('no file, process or OS access', () {
    expect(js.eval('typeof std + typeof os + typeof require + typeof fetch + typeof XMLHttpRequest'),
        'undefinedundefinedundefinedundefinedundefined');
  });

  test('a runaway loop stops at the budget and the engine keeps working', () {
    final sw = Stopwatch()..start();
    expect(() => js.eval('while (true) {}'), fails(JsStatus.timeout));
    expect(sw.elapsedMilliseconds, inInclusiveRange(450, 900));
    expect(js.eval('6 * 7'), 42);
  });

  test('catastrophic regex backtracking is interrupted too', () {
    final sw = Stopwatch()..start();
    expect(() => js.eval("/(a+)+b/.test('${'a' * 40}')"), fails(JsStatus.timeout));
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });

  test("a script can't outlive its time budget by turning the interrupt into a value", () {
    // Each of these once caught the interrupt and went on (patches/0002).
    const escapes = [
      'try { for (;;) {} } catch (e) {}',
      'try { for (;;) {} } finally {}',
      'new Promise(() => { for (;;) {} })',
      'Promise.try(() => { for (;;) {} })',
      '(async function* () { for (;;) {} })().next()',
      'Promise.all({ [Symbol.iterator]() { for (;;) {} } })',
      'Promise.race({ [Symbol.iterator]() { for (;;) {} } })',
      'Promise.resolve({ get then() { for (;;) {} } })',
      "try { { using x = { [Symbol.dispose]() { for (;;) {} } }; throw new Error('body'); } } catch (e) {}",
      "try { const s = new DisposableStack(); s.defer(() => { throw new Error('a'); }); s.defer(() => { for (;;) {} }); s.dispose(); } catch (e) {}",
      "try { for (const x of { [Symbol.iterator]() { return { next() { return { value: 1, done: false }; }, return() { for (;;) {} } }; } }) throw new Error('body'); } catch (e) {}",
      "try { Array.from({ [Symbol.iterator]() { return { next() { return { value: 1, done: false }; }, return() { for (;;) {} } }; } }, () => { throw new Error('body'); }); } catch (e) {}",
      'Error.prepareStackTrace = () => { for (;;) {} }; try { null.x; } catch (e) {}',
      'Error.stackTraceLimit = { valueOf() { for (;;) {} } }; try { null.x; } catch (e) {}',
      'for (;;) new Promise(function () { for (;;) {} })',
    ];
    final wrong = <String>[];
    for (final code in escapes) {
      for (final inJob in [false, true]) {
        final e = JsEngine(limits: const JsLimits(slice: Duration(milliseconds: 100)));
        final sw = Stopwatch()..start();
        try {
          e.eval(inJob ? 'Promise.resolve().then(() => { $code; }); 1' : '$code; 1');
          e.runJobs();
          wrong.add('${inJob ? 'job: ' : ''}$code finished');
        } on JsException catch (x) {
          if (x.status != JsStatus.timeout || sw.elapsedMilliseconds > 1000) {
            wrong.add('${inJob ? 'job: ' : ''}$code: ${x.status.name} after ${sw.elapsedMilliseconds} ms');
          } else if (e.eval('1 + 1') != 2) {
            wrong.add('${inJob ? 'job: ' : ''}$code: engine unusable after');
          }
        } finally {
          e.dispose();
        }
      }
    }
    expect(wrong, isEmpty);
  });

  test('running out of memory is reported as such, whatever runs out', () {
    // QuickJS reports it by building an error, which at the limit can fail too; growing an
    // object's properties there also crashed QuickJS-ng 0.18.0 (patches/0001).
    const patterns = {
      'properties': 'var o = {}; for (var i = 0;; i++) o["k" + i] = i;',
      'small objects': 'var a = []; for (var i = 0;; i++) a.push({i: i});',
      'strings': 'var a = []; for (var i = 0;; i++) a.push("s" + i);',
      'closures': 'var a = []; for (var i = 0;; i++) a.push(function () { return i; });',
      'arrays': 'var a = []; for (;;) a.push(new Array(100000).fill(1.5));',
      'maps': 'var m = new Map(); for (var i = 0;; i++) m.set("k" + i, {v: i});',
      'caught': 'try { var a = []; for (;;) a.push(new Array(1000).fill(1)); } catch (e) {} "went on"',
      'in an executor': 'for (;;) new Promise(function () { var a = []; for (;;) a.push({}); })',
    };
    final wrong = <String>[];
    for (final MapEntry(key: name, value: code) in patterns.entries) {
      for (var kb = 1024; kb <= 2560; kb += name == 'properties' ? 1 : 13) {
        final e = JsEngine(limits: JsLimits(memory: kb << 10, slice: const Duration(seconds: 10)));
        try {
          e.eval(code);
          wrong.add('$name @$kb KB finished');
        } on JsException catch (x) {
          if (x.status != JsStatus.outOfMemory || !x.message.contains('out of memory')) {
            wrong.add('$name @$kb KB: ${x.status.name} ${x.message.split('\n').first}');
          }
        } finally {
          e.dispose();
        }
      }
    }
    expect(wrong, isEmpty);
  });

  test('memory limit', () {
    final small = JsEngine(limits: const JsLimits(memory: 16 << 20));
    addTearDown(small.dispose);
    expect(() => small.eval('var a = []; for (;;) a.push(new Array(100000).fill(1.5));'), fails(JsStatus.outOfMemory));
    expect(small.eval('a = null; 6 * 7'), 42);
  });

  test('deep recursion is a RangeError, not a crash', () {
    expect(
        () => js.eval('function f(n) { return f(n + 1) + 1; } f(0)'),
        throwsA(isA<JsException>().having((e) => e.message, 'message', contains('Maximum call stack size exceeded'))));
    expect(js.eval('6 * 7'), 42);
  });

  // The rest of patches/0003 is checked under ASan (see VERSION): these are the ones
  // that show without it, as a crash, an abort or a hang.
  test('long chains of bound functions, proxies and iterators are RangeErrors, not crashes', () {
    final slow = JsEngine(limits: const JsLimits(memory: 512 << 20, slice: Duration(seconds: 10)));
    addTearDown(slow.dispose);
    const bind = 'var bind = Function.prototype.bind;';
    final chains = {
      'instanceof': '$bind var f = function () {};'
          ' for (var i = 0; i < 200000; i++) { f = bind.call(f); delete f.name; Object.setPrototypeOf(f, null); }'
          ' ({}) instanceof f',
      'Reflect.construct': '$bind var f = function () {};'
          ' for (var i = 0; i < 300000; i++) { f = bind.call(f); delete f.name; }'
          ' Reflect.construct(Object, [], f)',
      'iterator helpers': 'var it = [1, 2].values(); for (var i = 0; i < 100000; i++) it = it.map(x => x); it.next()',
    };
    for (final MapEntry(:key, :value) in chains.entries) {
      try {
        slow.eval(value);
      } on JsException catch (e) {
        expect(e.message, startsWith('RangeError'), reason: key);
      }
      expect(slow.eval('6 * 7'), 42, reason: key);
    }
  });

  test('freeing a symbol that is the last reference to its own WeakRef no longer aborts', () {
    js.eval('(function () { var key = Symbol("k"); var ref = new WeakRef(key);'
        ' var map = new WeakMap(); map.set(key, ref); ref = undefined; key = undefined; })()');
    js.gc();
    expect(js.eval('6 * 7'), 42);
  });

  test('eval inside a function cannot loop past the time budget', () {
    final sw = Stopwatch()..start();
    expect(() => js.eval('function f() { eval("for (;;) var x = 0;"); } f()'), fails(JsStatus.timeout));
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });

  test('new super() is a SyntaxError, not a jump to a script-chosen place', () {
    expect(
        () => js.eval('class A extends Object { constructor() { super();'
            ' try { throw 1; } finally { switch (Object) { case new super(): } } } }'),
        throwsA(isA<JsException>().having((e) => e.message, 'message', startsWith('SyntaxError'))));
  });

  test('deep recursion in a background isolate', () async {
    final r = await Isolate.run(() {
      final e = JsEngine();
      try {
        e.eval('function f(n) { return f(n + 1) + 1; } f(0)');
        return 'no error';
      } on JsException catch (x) {
        return '${x.message.split('\n').first} / ${e.eval('6 * 7')}';
      } finally {
        e.dispose();
      }
    });
    expect(r, 'RangeError: Maximum call stack size exceeded / 42');
  });

  test('Atomics.wait cannot block', () {
    expect(() => js.eval('Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10000)'), fails(JsStatus.error));
  });

  test('another isolate can stop a script', () async {
    final flag = calloc<Int32>();
    addTearDown(() => calloc.free(flag));
    final address = flag.address;
    final done = Isolate.run(() {
      final e = JsEngine(limits: const JsLimits(slice: Duration(seconds: 30)), stopFlag: Pointer.fromAddress(address));
      final sw = Stopwatch()..start();
      try {
        e.eval('for (;;) {}');
        return 'finished?';
      } on JsException catch (x) {
        // Starting the isolate takes part of the wait on slow runners, so only
        // check that it stopped long before its 30 s slice.
        return '${x.status.name}${sw.elapsedMilliseconds < 5000 ? ' in time' : ' late'}';
      } finally {
        e.dispose();
      }
    });
    await Future.delayed(const Duration(milliseconds: 300));
    flag.value = 1;
    expect(await done.timeout(const Duration(seconds: 10)), 'stopped in time');
  });

  test('messages and promise jobs', () {
    js.eval('var got = []; async function go(x) { __qjs_send("a" + x); await null; __qjs_send("b ✓"); got.push(x); }');
    js.call('go', [1]);
    expect(js.takeMessages(), ['a1']);
    expect(js.jobsPending, isTrue);
    js.runJobs();
    expect(js.takeMessages(), ['b ✓']);
    expect(js.eval('got'), [1]);
    expect(js.takeMessages(), isEmpty);
  });

  test('a runaway promise job is cut off', () {
    js.eval('Promise.resolve().then(function () { for (;;) {} })');
    expect(js.runJobs, fails(JsStatus.timeout));
    expect(js.eval('6 * 7'), 42);
  });

  test('memory accounting', () {
    final before = js.memoryUsed;
    js.eval('var big = new Array(200000).fill("x")');
    expect(js.memoryUsed, greaterThan(before + 1000000));
    js.eval('big = null');
    js.gc();
  });
}
