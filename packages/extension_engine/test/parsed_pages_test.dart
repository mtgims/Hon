import 'package:extension_engine/src/net.dart';
import 'package:extension_engine/src/credentials.dart';
import 'package:test/test.dart';

void main() {
  test('parsed pages are dropped once no select has used them for a while, and parse again when asked', () async {
    final net = NetHost(NetSetup(const NetConfig(keepParsed: Duration(milliseconds: 100)), const [], Credentials(nonce: 'n')));
    addTearDown(net.close);
    const html = '<ul><li>a</li><li>b</li></ul>';
    expect(net.select(html, 'li', null), hasLength(2));
    expect(net.parsed, 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    net.select(html, 'li', null);
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(net.parsed, 1, reason: 'a select restarts the wait');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(net.parsed, 0);
    expect([for (final m in net.select(html, 'li', null)) m['text']], ['a', 'b']);
  });
}
