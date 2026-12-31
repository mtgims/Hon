import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:qjs/qjs.dart';

void _wait((SendPort, int) start) {
  keepTimerWaiting();
  final (out, due) = start;
  final t = Timer(Duration(milliseconds: due), () => out.send(due));
  final cancel = ReceivePort();
  cancel.listen((_) => t.cancel());
  out.send(cancel.sendPort);
}

/// Writes which isolates' timers fired, in order. A process of its own: the order Dart's queue
/// is in depends on every timer in it.
Future<void> main() async {
  final inbox = ReceivePort();
  final from = StreamIterator<Object?>(inbox);
  late SendPort second;
  // In this order, dropping the second one leaves 900 behind 2000.
  for (final due in [2200, 2300, 2000, 2100, 600, 900, 800]) {
    await Isolate.spawn(_wait, (inbox.sendPort, due));
    await from.moveNext();
    if (due == 2300) second = from.current as SendPort;
  }
  second.send(null);
  final fired = <Object?>[];
  while (fired.length < 4) {
    await from.moveNext();
    fired.add(from.current);
  }
  stdout.writeln(fired);
  await stdout.flush();
  exit(0);
}
