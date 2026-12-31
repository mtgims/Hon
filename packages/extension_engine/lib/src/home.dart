import 'dart:async';
import 'dart:isolate';

import 'package:qjs/qjs.dart';

import 'awake.dart';
import 'net.dart';
import 'shared_transport.dart';
import 'transport.dart';

/// Another isolate group of this process, where extensions' engines run: it has a heap of its
/// own, so their garbage never stops the app's isolates, and threads of its own, which run below
/// the app's. [serveExtensions] is its other end.
class ExtensionHome implements JsHome {
  final SendPort _port;

  /// How long it may take to start an isolate.
  final Duration patience;
  final _gone = Completer<void>();

  /// Starts not answered yet.
  final _asked = <Completer<Object?>>{};

  /// [port] is what [serveExtensions] gave.
  ExtensionHome(this._port, {this.patience = const Duration(seconds: 20)}) {
    final exit = ReceivePort();
    exit.listen((_) {
      exit.close();
      _lose();
    });
    _port.send(['watch', exit.sendPort]);
  }

  void _lose() {
    if (lost) return;
    _gone.complete();
    for (final c in [..._asked]) {
      if (!c.isCompleted) c.completeError(const JsHomeLost());
    }
  }

  /// Once it ended or stopped answering; it starts no more engines. Those it runs may go on.
  Future<void> get gone => _gone.future;

  bool get lost => _gone.isCompleted;

  @override
  Future<void> start(List<Object?> boot, SendPort exit) async {
    if (lost) throw const JsHomeLost();
    final answered = Completer<Object?>();
    final reply = ReceivePort()
      ..listen((failed) {
        if (!answered.isCompleted) answered.complete(failed);
      });
    _asked.add(answered);
    try {
      _port.send(['start', boot, exit, reply.sendPort]);
      final failed = await Awake.within(answered.future, patience);
      if (failed != null) throw StateError('$failed');
    } on TimeoutException {
      _lose();
      throw const JsHomeLost();
    } finally {
      _asked.remove(answered);
      reply.close();
    }
  }
}

/// Starts engines for an [ExtensionHome] on this isolate's group, and sends [ready] the port for
/// it. Their HTTPS goes through one client, made by [platform] here. The isolate ends if that
/// client dies: its engines would get no answers any more.
Future<void> serveExtensions((SendPort ready, Transport Function()? platform) boot) async {
  final (ready, make) = boot;
  final shared = make == null ? null : await SharedTransport.start(make, onDied: Isolate.exit);
  final here = JsHere(NetHost.from(shared?.factory), true);
  final inbox = ReceivePort();
  inbox.listen((m) {
    switch (m) {
      case ['watch', final SendPort exit]:
        Isolate.current.addOnExitListener(exit);
      case ['start', final List<Object?> boot, final SendPort exit, final SendPort reply]:
        here.start(boot, exit).then((_) => reply.send(null), onError: (Object e) => reply.send('$e'));
    }
  });
  ready.send(inbox.sendPort);
}
