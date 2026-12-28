import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'sync_keys.dart';

/// No relay kept it: none could be reached, or each refused, [why].
class RelaysFailed implements Exception {
  const RelaysFailed(this.why);
  final String why;
  @override
  String toString() => why;
}

/// Something left in a [Room]: its name there, what it is and when it was left (seconds).
typedef Left = ({String name, Uint8List data, int at});

/// Where devices that have the same key leave things for each other: public Nostr relays, which
/// need no account and are run by many people. A thing has a name, and one left under the same name
/// takes its place. Relays see neither: only that somebody left something, when and roughly how long.
///
/// [most] relays of [relays] are used at once, the first that work; one that fails or refuses gives
/// its place to the next. None of them promises to keep anything, so whoever leaves something can
/// leave it again.
class Room {
  Room(this.key, {required this.relays, required this.connect, required this.onNotice, this.onReady, this.most = 4, this.again = const Duration(seconds: 20)});

  final SyncKey key;
  final List<String> relays;
  final Future<WebSocket> Function(Uri) connect;

  /// Hears of each notice ([leave]) by anyone, this device too: those there already, then each new one.
  final void Function(Left) onNotice;

  /// Told each time a relay has said all it had.
  final void Function()? onReady;
  final int most;

  /// How long a relay that failed is left alone, doubled each time up to 32 times that.
  final Duration again;

  /// The most one thing can hold.
  static const mostBytes = 44900;

  /// What a relay may send: the longest message, and how many things for one question.
  static const mostMessage = 128 << 10, mostEvents = 1000;

  static const _answer = Duration(seconds: 15);
  static const _kind = 30078;

  late final Future<String> _author = _run(_authorOf, key.bytes);
  final _open = <String, _Relay>{};
  final _rest = <String, ({AwakeTimer until, int times})>{};
  final _opening = <String>{};
  final _heard = <String, (int, String)>{};
  final _lastAt = <String, int>{};
  var _after = 0;
  Completer<void>? _change;
  var _closed = false;
  String _why = '';

  /// Relays in use now, and why the last one that failed did.
  Iterable<String> get inUse => _open.keys;

  /// False while a relay is still being tried, which may be in use in a moment.
  bool get settled => _opening.isEmpty;
  String get lastFailure => _why;

  void open() => _fill();

  /// Whatever is left from now on is newer than [at] ([Left.at]), also when the clock was put back:
  /// relays keep the newest, and wouldn't take it.
  void after(int at) => _after = max(_after, at);

  void _fill() {
    if (_closed) return;
    for (final r in relays) {
      if (_open.length + _opening.length >= most) return;
      if (_open.containsKey(r) || _opening.contains(r) || (_rest[r]?.until.isActive ?? false)) continue;
      _opening.add(r);
      unawaited(_join(r));
    }
  }

  Future<void> _join(String url) async {
    _Relay? r;
    try {
      final author = await _author;
      final socket = connect(Uri.parse(url));
      final ws = await Awake.within(socket, _answer, onTimeout: () {
        // It may still open: nobody would close it.
        unawaited(socket.then((s) => s.close().then((_) {}, onError: (_) {}), onError: (_) {}));
        throw TimeoutException(null);
      });
      if (_closed) {
        unawaited(ws.close().then((_) {}, onError: (_) {}));
        return;
      }
      r = _Relay(url, ws, (why) => _lost(url, r!, why));
      _opening.remove(url);
      _open[url] = r;
      _changed();
      await r.ask({'authors': [author], 'kinds': [_kind], '#t': ['n']}, (e) => _notice(e), follow: true);
      _rest.remove(url);
      if (!_closed) onReady?.call();
    } on Object catch (e) {
      _opening.remove(url);
      r == null ? _leaveAlone(url, _said(e)) : r.close(_said(e));
    }
  }

  static String _said(Object e) => switch (e) {
        TimeoutException() => 'no answer',
        RelaysFailed(:final why) => why,
        WebSocketException(:final message) || SocketException(:final message) || HandshakeException(:final message) => message,
        _ => '$e',
      };

  void _lost(String url, _Relay r, String why) {
    if (!identical(_open[url], r)) return;
    _open.remove(url);
    if (!_closed) _leaveAlone(url, why);
  }

  void _leaveAlone(String url, String why) {
    if (_closed) return;
    _why = '${Uri.parse(url).host}: $why';
    final times = (_rest[url]?.times ?? -1) + 1;
    _rest[url]?.until.cancel();
    _rest[url] = (until: Awake.timer(again * (1 << min(times, 5)), _fill), times: times);
    _changed();
    _fill();
  }

  void _changed() {
    _change?.complete();
    _change = null;
  }

  /// Leaves [data] under [name]. A [notice] is heard by the others at once ([onNotice]); anything
  /// else they [fetch] by its name. [keep]: how long relays need it, for those that heed that.
  /// Done once a relay kept it; the others in use get it too. [onKept] hears of each that did,
  /// also after that.
  Future<void> leave(String name, Uint8List data, {bool notice = false, Duration? keep, void Function(String url)? onKept}) async {
    if (data.length > mostBytes) throw ArgumentError('${data.length} bytes under one name');
    // Of two with the same second a relay keeps either.
    final at = [DateTime.now().millisecondsSinceEpoch ~/ 1000, (_lastAt[name] ?? 0) + 1, _after + 1].reduce(max);
    _lastAt[name] = at;
    final (:id, :json) = await _run(_event, (key: key.bytes, name: name, data: data, at: at, notice: notice, until: keep == null ? null : at + keep.inSeconds));
    final tried = <_Relay>{}, refusedBy = <String>{}, kept = Completer<void>();
    final limit = Awake.timer(_answer * 2);
    var asking = 0;
    var refused = '';
    try {
      while (!kept.isCompleted) {
        if (_closed) throw const RelaysFailed('closed');
        final change = _change ??= Completer<void>();
        for (final r in _open.values.where(tried.add).toList()) {
          asking++;
          unawaited(r.put(id, json).then((why) {
            asking--;
            if (why == null) {
              onKept?.call(r.url);
              if (!kept.isCompleted) kept.complete();
              return;
            }
            if (r.open) refusedBy.add(r.url);
            refused = '${Uri.parse(r.url).host}: $why';
            r.close(why);
            _changed();
          }));
        }
        if (asking == 0 && (!limit.isActive || refusedBy.length == relays.length)) throw RelaysFailed(refused.isNotEmpty ? refused : _why.isNotEmpty ? _why : 'no answer');
        await Future.any([kept.future, change.future, Awake.within(kept.future, const Duration(seconds: 1), onTimeout: () {})]);
      }
    } finally {
      limit.cancel();
    }
  }

  /// What was left under [names], the newest of each that any relay in use has.
  Future<Map<String, Uint8List>> fetch(Iterable<String> names) async {
    final author = await _author, tags = await _run(_tagsOf, (key.bytes, [...names]));
    final found = <String, (int, String, String)>{};
    final missing = {...tags.keys};
    // One relay after another, for what the last ones didn't have: they mostly have the same.
    for (final r in [..._open.values]) {
      for (var i = 0, l = missing.toList(); i < l.length; i += _together) {
        try {
          await r.ask({'authors': [author], 'kinds': [_kind], '#d': l.sublist(i, min(i + _together, l.length))}, (e) {
            final (:tag, :at, :id, :content) = e;
            final had = found[tag];
            if (tags.containsKey(tag) && (had == null || at > had.$1 || (at == had.$1 && id.compareTo(had.$2) < 0))) found[tag] = (at, id, content);
          });
        } on RelaysFailed catch (e) {
          r.close(e.why);
          break;
        }
      }
      missing.removeAll(found.keys);
      if (missing.isEmpty) break;
    }
    return _run(_openAll, (key.bytes, {for (final MapEntry(key: tag, :value) in found.entries) tag: value.$3}));
  }

  static const _together = 8;

  void _notice(_Event e) {
    if (_closed) return;
    final had = _heard[e.tag];
    if (had != null && (e.at < had.$1 || (e.at == had.$1 && e.id.compareTo(had.$2) >= 0))) return;
    final left = _opened(key, e.tag, e.content);
    if (left == null) return;
    _heard[e.tag] = (e.at, e.id);
    _lastAt[left.name] = max(e.at, _lastAt[left.name] ?? 0);
    onNotice((name: left.name, data: left.data, at: e.at));
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final r in [..._open.values]) {
      r.close('closed');
    }
    _open.clear();
    for (final r in _rest.values) {
      r.until.cancel();
    }
    _changed();
  }
}

typedef _Event = ({String tag, int at, String id, String content});

class _Relay {
  _Relay(this.url, this._ws, this._onClosed) {
    _ws.pingInterval = const Duration(seconds: 25);
    _ws.listen(_heard, onError: (Object e) => close(Room._said(e)), onDone: () => close(_ws.closeReason ?? 'it hung up'));
  }
  final String url;
  final WebSocket _ws;
  final void Function(String why) _onClosed;
  final _puts = <String, Completer<(bool, String)>>{};
  final _asks = <String, ({void Function(_Event) on, Completer<void> end})>{};
  final _sent = <String, int>{};
  var _n = 0;
  String? _closed;
  bool get open => _closed == null;

  void _heard(Object? m) {
    if (m is! String) return;
    if (m.length > Room.mostMessage) return close('it sent too much');
    try {
      switch (jsonDecode(m)) {
        case ['OK', final String id, final bool ok, ...final rest]:
          _puts.remove(id)?.complete((ok, '${rest.firstOrNull ?? ''}'));
        case ['EVENT', final String sub, {'id': final String id, 'created_at': final int at, 'tags': final List tags, 'content': final String content}]:
          final tag = tags.whereType<List>().where((t) => t.length > 1 && t[0] == 'd').firstOrNull?[1];
          if (_asks[sub]?.end.isCompleted == false && (_sent[sub] = (_sent[sub] ?? 0) + 1) > Room.mostEvents) return close('it sent too much');
          if (tag is String) _asks[sub]?.on((tag: tag, at: at, id: id, content: content));
        case ['EOSE', final String sub]:
          final a = _asks[sub];
          if (a != null && !a.end.isCompleted) a.end.complete();
        case ['CLOSED', final String sub, ...final rest]:
          final a = _asks.remove(sub);
          final why = RelaysFailed('${rest.firstOrNull ?? 'refused'}');
          a == null || a.end.isCompleted ? close(why.why) : a.end.completeError(why);
      }
    } on FormatException {
      close('it answered with something else');
    }
  }

  /// Null when it's kept, else why not.
  Future<String?> put(String id, String event) async {
    for (var wait = 1;; wait *= 2) {
      if (_closed case final why?) return why;
      final c = _puts[id] = Completer();
      _ws.add('["EVENT",$event]');
      final (ok, why) = await Awake.within(c.future, Room._answer, onTimeout: () => (false, 'no answer'));
      // One that has a newer one, or this one already, is fine.
      if (ok || why.startsWith('duplicate')) return null;
      if (!why.startsWith('rate-limited') || wait > 8) return why;
      await Future<void>.delayed(Duration(seconds: wait));
    }
  }

  /// Everything there that [filter] picks, and with [follow] what comes after.
  Future<void> ask(Map<String, Object> filter, void Function(_Event) on, {bool follow = false}) async {
    if (_closed case final why?) throw RelaysFailed(why);
    final sub = 's${_n++}', end = Completer<void>();
    _asks[sub] = (on: on, end: end);
    _ws.add(jsonEncode(['REQ', sub, filter]));
    await Awake.within(end.future, Room._answer, onTimeout: () => throw const RelaysFailed('no answer'));
    if (follow || _closed != null) return;
    _asks.remove(sub);
    _sent.remove(sub);
    _ws.add(jsonEncode(['CLOSE', sub]));
  }

  void close(String why) {
    if (_closed != null) return;
    _closed = why.isEmpty ? 'it hung up' : why;
    for (final c in [..._puts.values]) {
      c.complete((false, _closed!));
    }
    _puts.clear();
    for (final a in [..._asks.values]) {
      if (!a.end.isCompleted) a.end.completeError(RelaysFailed(_closed!));
    }
    _asks.clear();
    unawaited(_ws.close().then((_) {}, onError: (_) {}));
    _onClosed(_closed!);
  }
}

// ---------------------------------------------------------------- off the UI's isolate

// A signature takes longer than a frame has.
Future<R> _run<A, R>(R Function(A) f, A arg) => Isolate.run(() => f(arg));

String _authorOf(Uint8List key) => SyncKey(key).relay.public;

// The name a relay sees: one only who has the key can tell the meaning of.
String _tag(SyncKey key, String name) => _hex(hkdf(key.bytes, Uint8List(0), 'hon-sync/1 name $name', 16));

Map<String, String> _tagsOf((Uint8List, List<String>) a) {
  final key = SyncKey(a.$1);
  return {for (final n in a.$2) _tag(key, n): n};
}

({String id, String json}) _event(({Uint8List key, String name, Uint8List data, int at, bool notice, int? until}) a) {
  final key = SyncKey(a.key), relay = key.relay, tag = _tag(key, a.name), name = utf8.encode(a.name);
  final content = base64.encode(key.seal(Uint8List.fromList([name.length, ...name, ...a.data]), tag));
  final tags = [
    ['d', tag],
    ['t', a.notice ? 'n' : 'p'],
    if (a.until case final u?) ['expiration', '$u'],
  ];
  final id = Uint8List.fromList(sha256.convert(utf8.encode(jsonEncode([0, relay.public, a.at, Room._kind, tags, content]))).bytes);
  return (
    id: _hex(id),
    json: jsonEncode({'id': _hex(id), 'pubkey': relay.public, 'created_at': a.at, 'kind': Room._kind, 'tags': tags, 'content': content, 'sig': relay.sign(id)}),
  );
}

Map<String, Uint8List> _openAll((Uint8List, Map<String, String>) a) {
  final key = SyncKey(a.$1);
  return {
    for (final MapEntry(key: tag, :value) in a.$2.entries)
      if (_opened(key, tag, value) case final l?) l.name: l.data,
  };
}

/// What a relay gave under [tag], if it was left there by someone with [key]: a relay can't change
/// it, make one up, or give one thing for another.
({String name, Uint8List data})? _opened(SyncKey key, String tag, String content) {
  try {
    final b = key.open(base64.decode(content), tag);
    if (b == null || b.isEmpty || b.length < 1 + b[0]) return null;
    return (name: utf8.decode(Uint8List.sublistView(b, 1, 1 + b[0])), data: Uint8List.sublistView(b, 1 + b[0]));
  } on FormatException {
    return null;
  }
}

String _hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
