import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show BrowserCheckPass;
import 'package:hon/extensions/web_pages.dart';

/// A hidden page as a web engine runs one: what [hiddenCheckJs] finds on it, and the cookies the
/// site has set once it's open. Android and Apple pages share the app's cookies, so [before]
/// is what was there already.
class FakeHiddenPage implements HiddenPage {
  final String state;
  final List<PageCookie> before, after;
  final String? Function(String js)? answer;
  final String userAgentIs;

  /// Calls the web engine never answers (`open`, `eval`, `cookies`, `close`), as when its page
  /// stops responding; [opening], when given, is when `open` answers.
  final Set<String> silent;
  final Future<void>? opening;

  /// What a page that watches itself (Android's) reports; null for one Hon asks every tick.
  final Stream<PageSeen>? reports;
  FakeHiddenPage(
      {this.state = 'page',
      this.before = const [],
      this.after = const [],
      this.answer,
      this.userAgentIs = 'Browser/1',
      this.silent = const {},
      this.opening,
      this.reports});

  final watched = <(String js, Uri? url)>[];

  @override
  Stream<PageSeen>? watch(String js, Uri? url, Duration every) {
    if (reports == null) return null;
    watched.add((js, url));
    return reports;
  }

  Uri? opened;
  bool closed = false;

  @override
  Future<void> open(Uri url, String? html) async {
    await _answer('open');
    await opening;
    opened = url;
  }

  var evals = 0;

  @override
  Future<String?> eval(String js) async {
    evals++;
    await _answer('eval');
    return js == hiddenCheckJs ? state : answer?.call(js);
  }

  @override
  Future<void> close() async {
    await _answer('close');
    closed = true;
  }

  @override
  Future<List<PageCookie>> cookies(Uri url) async {
    await _answer('cookies');
    return opened == null ? before : after;
  }

  Future<void> _answer(String call) => silent.contains(call) ? Completer<void>().future : Future.value();

  @override
  Future<String?> userAgent() async => userAgentIs;
}

class FakeWebPages implements WebPages {
  @override
  String? missing;

  /// The next hidden page, given what it's for.
  FakeHiddenPage Function({required bool check, required String cookie})? next;

  /// Whose each page was, in order.
  final owners = <String>[];

  /// Whether each page, and each shown check, was a plain one, in order.
  final plains = <bool>[];

  /// What the user did on a sign-in page or a shown check: null is backing out.
  Future<SignedIn?> Function(Uri start)? signedIn;
  Future<BrowserCheckPass?> Function(Uri url, List<String> cookies)? checked;

  final pages = <FakeHiddenPage>[];

  FakeWebPages({this.missing, this.next, this.signedIn, this.checked});

  @override
  Future<void> look() async {}

  @override
  HiddenPage hidden({bool check = false, String cookie = '', String owner = '', bool plain = false}) {
    plains.add(plain);
    owners.add(owner);
    final p = next!(check: check, cookie: cookie);
    pages.add(p);
    return p;
  }

  @override
  Future<SignedIn?> signIn({required String name, required Uri start, required List<String> hosts, required List<String> needed}) async =>
      signedIn?.call(start);

  @override
  Future<BrowserCheckPass?> showCheck({required String name, required Uri url, List<String> cookies = const [], bool plain = false}) async {
    plains.add(plain);
    return checked?.call(url, cookies);
  }
}
