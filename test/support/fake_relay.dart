import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A Nostr relay on this computer, as the public ones measured on 2026-12-27 behave: it keeps the
/// newest event of each name, answers OK with a reason when it refuses one, and closes a
/// connection that doesn't ask anything of it only when told to.
class FakeRelay {
  FakeRelay._(this._server);
  final HttpServer _server;
  final _open = <WebSocket, Map<String, Map>>{};

  /// By author, kind and `d`, as a relay replaces them.
  final events = <String, Map>{};

  /// Every event it was sent, also those it refused.
  final sent = <Map>[];
  int connections = 0;

  /// nos.lol and nostr.mom: 60 KB of content went in, 120 KB didn't.
  int mostBytes = 65536;

  /// offchain.pub: "rate-limited" past so many within a second; null for no limit.
  int? perSecond;

  /// nostr.oxtr.dev: everything is refused, with this.
  String? refuses;

  /// relay.damus.io: 503 instead of a connection.
  bool down = false;

  /// It takes a connection and never answers.
  bool silent = false;

  /// It says OK and keeps nothing.
  bool forgets = false;

  /// Sent to everyone who asks something, before the answer.
  List<Object> floods = const [];

  static Future<FakeRelay> start() async {
    final r = FakeRelay._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    r._server.listen(r._serve);
    return r;
  }

  String get url => 'ws://127.0.0.1:${_server.port}';

  Future<void> _serve(HttpRequest q) async {
    if (down) {
      q.response.statusCode = 503;
      await q.response.close();
      return;
    }
    final ws = await WebSocketTransformer.upgrade(q);
    connections++;
    final asks = _open[ws] = {};
    ws.listen((m) => _heard(ws, asks, jsonDecode(m as String) as List), onDone: () => _open.remove(ws));
  }

  final _times = <DateTime>[];

  /// What is said to a connection that closed meanwhile is lost, as with a real relay.
  void _say(WebSocket ws, String what) {
    if (_open.containsKey(ws) && ws.readyState == WebSocket.open) ws.add(what);
  }

  void _heard(WebSocket ws, Map<String, Map> asks, List m) {
    if (silent) return;
    switch (m) {
      case ['EVENT', final Map e]:
        sent.add(e);
        final why = _refusal(e);
        _say(ws, jsonEncode(['OK', e['id'], why == null, why ?? '']));
        if (why != null) return;
        final at = _place(e), had = events[at];
        if (had != null && ((had['created_at'] as int) > (e['created_at'] as int) || (had['created_at'] == e['created_at'] && '${had['id']}'.compareTo('${e['id']}') <= 0))) return;
        if (!forgets) events[at] = e;
        for (final MapEntry(key: w, value: a) in _open.entries) {
          for (final MapEntry(key: sub, value: f) in a.entries) {
            if (_picks(f, e)) _say(w, jsonEncode(['EVENT', sub, e]));
          }
        }
      case ['REQ', final String sub, final Map f]:
        asks[sub] = f;
        for (final x in floods) {
          _say(ws, x is String ? x : jsonEncode(['EVENT', sub, x]));
        }
        for (final e in events.values.where((e) => _picks(f, e))) {
          _say(ws, jsonEncode(['EVENT', sub, e]));
        }
        _say(ws, jsonEncode(['EOSE', sub]));
      case ['CLOSE', final String sub]:
        asks.remove(sub);
    }
  }

  String? _refusal(Map e) {
    if (refuses case final why?) return why;
    final size = jsonEncode(e).length;
    if (size > mostBytes) return 'invalid: event too large: $size';
    if (perSecond case final n?) {
      final now = DateTime.now();
      _times.removeWhere((t) => now.difference(t) > const Duration(seconds: 1));
      if (_times.length >= n) return 'rate-limited: slow down (retry in 1 s)';
      _times.add(now);
    }
    return null;
  }

  static String _tag(Map e, String name) => [for (final t in e['tags'] as List) if ((t as List)[0] == name) t[1] as String].firstOrNull ?? '';
  static String _place(Map e) => '${e['pubkey']} ${e['kind']} ${_tag(e, 'd')}';

  static bool _picks(Map f, Map e) =>
      (f['authors'] as List).contains(e['pubkey']) &&
      (f['kinds'] as List).contains(e['kind']) &&
      (f['#d'] == null || (f['#d'] as List).contains(_tag(e, 'd'))) &&
      (f['#t'] == null || (f['#t'] as List).contains(_tag(e, 't')));

  /// Everyone connected is cut off.
  Future<void> hangUp() async {
    final all = [..._open.keys];
    _open.clear();
    await Future.wait([for (final ws in all) ws.close()]);
  }

  Future<void> close() async {
    await _server.close(force: true);
    await hangUp();
  }
}
