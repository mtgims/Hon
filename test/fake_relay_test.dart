import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';

void main() {
  test('what comes in while the relay hangs up is not answered', () async {
    final relay = await FakeRelay.start();
    addTearDown(relay.close);
    final heard = <Object?>[];
    final clients = [for (var i = 0; i < 20; i++) await WebSocket.connect(relay.url)..listen(heard.add)];
    while (relay.connections < 20) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final c in clients) {
      c.add(jsonEncode(['EVENT', {'id': 'a', 'pubkey': 'p', 'kind': 1, 'created_at': 1, 'tags': <Object>[]}]));
    }
    await relay.hangUp();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(relay.sent, isNotEmpty, reason: 'some were on their way');
    expect(heard, isEmpty);
  });
}
