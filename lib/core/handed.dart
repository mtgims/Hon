import 'dart:isolate';
import 'dart:typed_data';

/// [work] on [bytes] in an isolate of its own. Sent as they are, copying them there would hold up
/// this one several times longer. What [work] captures is sent too.
Future<R> handed<R>(Uint8List bytes, R Function(Uint8List) work) => _run(TransferableTypedData.fromList([bytes]), work);

Future<R> _run<R>(TransferableTypedData sent, R Function(Uint8List) work) => Isolate.run(() => work(sent.materialize().asUint8List()));
