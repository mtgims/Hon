import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass;
import 'package:hon/extensions/web_pages.dart';

/// A hidden page as a web engine runs one: what [pageStateJs] finds on it, and the cookies the
/// site has set once it's open. Android and Apple pages share the app's cookies, so [before]
/// is what was there already.
class FakeHiddenPage implements HiddenPage {
  final String state;
  final List<PageCookie> before, after;
  final String? Function(String js)? answer;
  final String userAgentIs;
  FakeHiddenPage({this.state = 'page', this.before = const [], this.after = const [], this.answer, this.userAgentIs = 'Browser/1'});

  Uri? opened;
  bool closed = false;

  @override
  Future<void> open(Uri url, String? html) async => opened = url;

  @override
  Future<String?> eval(String js) async => js == pageStateJs ? state : answer?.call(js);

  @override
  Future<void> close() async => closed = true;

  @override
  Future<List<PageCookie>> cookies(Uri url) async => opened == null ? before : after;

  @override
  Future<String?> userAgent() async => userAgentIs;
}

class FakeWebPages implements WebPages {
  @override
  String? missing;

  /// The next hidden page, given what it's for.
  FakeHiddenPage Function({required bool check, required String cookie})? next;

  /// What the user did on a sign-in page or a shown check: null is backing out.
  Future<SignedIn?> Function(Uri start)? signedIn;
  Future<BrowserCheckPass?> Function(Uri url, List<String> cookies)? checked;

  final pages = <FakeHiddenPage>[];

  FakeWebPages({this.missing, this.next, this.signedIn, this.checked});

  @override
  Future<void> look() async {}

  @override
  HiddenPage hidden({bool check = false, String cookie = ''}) {
    final p = next!(check: check, cookie: cookie);
    pages.add(p);
    return p;
  }

  @override
  Future<SignedIn?> signIn({required String name, required Uri start, required List<String> hosts, required List<String> needed}) async =>
      signedIn?.call(start);

  @override
  Future<BrowserCheckPass?> showCheck({required String name, required Uri url, List<String> cookies = const []}) async => checked?.call(url, cookies);
}
