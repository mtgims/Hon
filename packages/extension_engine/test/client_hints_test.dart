import 'package:extension_engine/extension_engine.dart';
import 'package:test/test.dart';

void main() {
  keepTimerWaiting();
  // What those Chrome releases sent, as seen in their requests.
  test('the brand list is the one each Chrome release sends', () {
    String ua(String v, [String os = 'Windows NT 10.0; Win64; x64']) => 'Mozilla/5.0 ($os) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$v Safari/537.36';
    expect(clientHints(ua('120.0.0.0'))['sec-ch-ua'], '"Not_A Brand";v="8", "Chromium";v="120", "Google Chrome";v="120"');
    expect(clientHints(ua('124.0.0.0'))['sec-ch-ua'], '"Chromium";v="124", "Google Chrome";v="124", "Not-A.Brand";v="99"');
    expect(clientHints(ua('131.0.0.0')), {
      'sec-ch-ua': '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
      'sec-ch-ua-mobile': '?0',
      'sec-ch-ua-platform': '"Windows"',
    });
  });

  // What Android's web view 159 reported for itself (navigator.userAgentData) on a phone.
  test("Android's web view says so, and that it is mobile", () {
    final h = clientHints('Mozilla/5.0 (Linux; Android 14; SM-A536B Build/AP2A.240905.003; wv) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Version/4.0 Chrome/159.0.8154.107 Mobile Safari/537.36');
    expect(h, {
      'sec-ch-ua': '"Android WebView";v="159", "Not/A)Brand";v="8", "Chromium";v="159"',
      'sec-ch-ua-mobile': '?1',
      'sec-ch-ua-platform': '"Android"',
    });
  });

  test('only Chromium browsers, only over HTTPS, and never over the caller\'s own', () {
    const firefox = 'Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0';
    expect(clientHints(firefox), isEmpty);
    const chrome = {'user-agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'};
    expect(withClientHints(Uri.parse('http://site.test/'), chrome), chrome);
    expect(withClientHints(Uri.parse('https://site.test/'), chrome)['sec-ch-ua-platform'], '"Linux"');
    final own = {...chrome, 'sec-ch-ua': '"Mine";v="1"'};
    expect(withClientHints(Uri.parse('https://site.test/'), own), own);
  });
}
