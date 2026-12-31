import 'dart:convert';
import 'dart:ffi';

import 'package:extension_engine/extension_engine.dart';
import 'package:extension_engine/src/credentials.dart';
import 'package:extension_engine/src/net.dart';
import 'package:test/test.dart';

void main() {
  keepTimerWaiting();
  test('parsed pages are dropped once no select has used them for a while, and parse again when asked', () async {
    final net = NetHost(NetSetup(const NetConfig(keepParsed: Duration(milliseconds: 100)), const [], Credentials(nonce: 'n')));
    addTearDown(net.close);
    const html = '<ul><li>a</li><li>b</li></ul>';
    List<Object?> select() {
      final j = net.select(html, 'li', null);
      try {
        return jsonDecode(utf8.decode(j.data.asTypedList(j.length))) as List;
      } finally {
        j.release();
      }
    }

    expect(select(), hasLength(2));
    expect(net.parsed, 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    select();
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(net.parsed, 1, reason: 'a select restarts the wait');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(net.parsed, 0);
    expect([for (final m in select()) (m! as Map)['text']], ['a', 'b']);
  });
}
