import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// Passes bytes on between who connects and [port], and keeps what went each way.
class Tap {
  Tap._(this._server);
  final ServerSocket _server;
  final toServer = <int>[], toCaller = <int>[];
  Uint8List Function(Uint8List)? change;

  /// Both ends are cut off once so many bytes went to the caller; null for never.
  int? cutAfter;
  int get port => _server.port;

  static Future<Tap> on(int port) async {
    final t = Tap._(await ServerSocket.bind('127.0.0.1', 0));
    addTearDown(t._server.close);
    t._server.listen((a) async {
      final b = await Socket.connect('127.0.0.1', port);
      for (final s in [a, b]) {
        unawaited(s.done.then((_) {}, onError: (_) {}));
      }
      a.listen((x) {
        t.toServer.addAll(x);
        b.add(t.change?.call(x) ?? x);
      }, onDone: b.destroy, onError: (_) => b.destroy());
      b.listen((x) {
        t.toCaller.addAll(x);
        if (t.cutAfter case final n? when t.toCaller.length > n) {
          a.destroy();
          b.destroy();
          return;
        }
        a.add(x);
      }, onDone: a.destroy, onError: (_) => a.destroy());
    });
    return t;
  }
}
