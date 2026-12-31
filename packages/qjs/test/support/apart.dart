import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:qjs/qjs.dart';

/// Run with [Isolate.spawnUri], so in an isolate group of its own: starts the workers it's sent.
void main(List<String> args, SendPort ready) {
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  inbox.listen((m) => const JsHere(DoubleHost.create, true).start((m as List)[0] as List<Object?>, m[1] as SendPort));
}

class Apart implements JsHome {
  final SendPort _port;
  Apart._(this._port);

  static Future<Apart> open() async {
    final ready = ReceivePort();
    await Isolate.spawnUri(Uri.base.resolve('test/support/apart.dart'), const [], ready.sendPort);
    return Apart._(await ready.first as SendPort);
  }

  @override
  Future<void> start(List<Object?> boot, SendPort exit) async => _port.send([boot, exit]);
}

Object? answer(String op, Object? arg) => switch (op.replaceFirst('local', '').toLowerCase()) {
      'text' => arg,
      'bytes' => Uint8List.fromList((arg as List).cast()),
      _ => JsJsonText('$arg'),
    };

Object? describe(Object? v) => switch (v) {
      Uint8List b => b.length > 10 ? ['bytes', b.length, b[300]] : ['bytes', ...b],
      Map m => {for (final e in m.entries) e.key: describe(e.value)},
      List l => [for (final x in l) describe(x)],
      _ => v,
    };

/// How low the calling thread's priority is, on Linux.
final nice = DynamicLibrary.process().lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>('getpriority');

class DoubleHost extends JsLocalHost {
  final int factor;
  DoubleHost(this.factor);
  static JsLocalHost create(Object? config) => DoubleHost(config as int? ?? 1);

  @override
  bool handles(String op) => op == 'double' || op == 'localBoom' || op.startsWith('local');

  @override
  Future<Object?> run(String op, List<Object?> args) async {
    if (op == 'localNice') return nice(0, 0);
    if (op == 'localKinds') return describe(args);
    if (op == 'localTyped') return JsUint8Array(Uint8List.fromList((args.first as List).cast()));
    if (op != 'localBoom' && op.startsWith('local')) return answer(op, args.first);
    if (op == 'localBoom') throw JsHostError('nope', 'local failure');
    await Future.delayed(const Duration(milliseconds: 5));
    final r = (args.first as num) * factor;
    post({'doubled': r});
    return r;
  }
}
