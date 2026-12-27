import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'relays.dart';
import 'sync_keys.dart';
import 'work.dart';

enum LinkProblem {
  /// Cancel was tapped on the device that shows the code.
  refused,

  /// Another device used the code first.
  used,

  /// Nobody came, or nobody answered, while the code was good.
  expired,
}

class LinkFailed implements Exception {
  const LinkFailed(this.problem);
  final LinkProblem problem;
  @override
  String toString() => 'LinkFailed: ${problem.name}';
}

/// Another device, as it calls itself, and its [DeviceKey.public].
typedef OtherDevice = ({String name, String public});

/// The place on the relays devices with a key meet at.
typedef Rooms = Room Function(SyncKey key, void Function(Left) onNotice, {void Function()? onReady});

const linkTime = Duration(minutes: 10);

/// The device that shows [code]. The first device that comes with it is [guest]; nothing is handed
/// over until [accept], and then only that device can read it, not everyone who saw the code.
class LinkOffer {
  LinkOffer(this._rooms, {required this.name, required this.keys}) {
    _limit = Awake.timer(linkTime, () => _fail(const LinkFailed(LinkProblem.expired)));
    _guest.future.ignore();
    unawaited(_open());
  }

  final Rooms _rooms;
  final String name;
  final SyncKeys keys;
  final code = LinkCode.random();
  late final AwakeTimer _limit;
  final _guest = Completer<OtherDevice>();
  Room? _room;
  var _closed = false;

  /// Throws [LinkFailed] when the time is up, [Stopped] when closed.
  Future<OtherDevice> get guest => _guest.future;

  Future<void> _open() async {
    final key = await code.key();
    if (_closed) return;
    _room = _rooms(key, _heard)..open();
  }

  void _heard(Left l) {
    if (l.name != _asks || _guest.isCompleted) return;
    if (_device(l.data) case final d?) _guest.complete(d);
  }

  void _fail(Object e) {
    if (!_guest.isCompleted) _guest.completeError(e);
  }

  /// Hands [keys] to the [guest]. Done once a relay has it.
  Future<OtherDevice> accept() async {
    final to = await guest;
    final sealed = await _run(_sealFor, (keys.device.secret, to.public, keys.shared.bytes));
    await _answer({'name': name, 'public': keys.device.public, 'to': to.public, 'key': base64.encode(sealed)});
    close();
    return to;
  }

  Future<void> refuse() async {
    final to = await guest;
    await _answer({'to': to.public, 'no': true});
    close();
  }

  Future<void> _answer(Map<String, Object> a) async {
    final room = _room;
    if (_closed || room == null) throw const Stopped();
    await room.leave(_answers, utf8.encode(jsonEncode(a)), notice: true, keep: linkTime);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _limit.cancel();
    _room?.close();
    _fail(const Stopped());
  }
}

/// The device the [code] is entered on: asks to be let in as [name] and waits for the answer.
/// Throws [LinkFailed], [RelaysFailed] or [Stopped].
Future<({SyncKeys keys, OtherDevice host})> joinWith(LinkCode code, Rooms rooms, {required String name, required Stop stop}) async {
  final device = DeviceKey.random(), answer = Completer<Map>();
  final key = await stop.step(code.key());
  final room = rooms(key, (l) {
    if (l.name != _answers || answer.isCompleted) return;
    if (_json(l.data) case final a?) answer.complete(a);
  });
  try {
    room.open();
    final public = await stop.step(_run(_publicOf, device.secret));
    await stop.within(room.leave(_asks, utf8.encode(jsonEncode({'name': name, 'public': public})), notice: true, keep: linkTime), linkTime);
    final a = await stop.within(answer.future, linkTime, onTimeout: () => throw const LinkFailed(LinkProblem.expired));
    if (a['to'] != public) throw const LinkFailed(LinkProblem.used);
    if (a['no'] == true) throw const LinkFailed(LinkProblem.refused);
    final host = _deviceOf(a), sealed = a['key'];
    if (host == null || sealed is! String) throw const FormatException('Not an answer');
    final shared = await stop.step(_run(_openFrom, (device.secret, host.public, base64.decode(sealed))));
    if (shared == null) throw const FormatException('Not an answer');
    return (keys: SyncKeys(SyncKey(shared), device), host: host);
  } finally {
    room.close();
  }
}

const _asks = 'link/asks', _answers = 'link/answers', _what = 'link/key';

/// A name another device gave itself, as it's shown.
String deviceName(String name) =>
    String.fromCharCodes(name.replaceAll(RegExp(r'[\x00-\x1f\u200e\u200f\u202a-\u202e\u2066-\u2069]'), ' ').trim().runes.take(40));

OtherDevice? _device(Uint8List data) => switch (_json(data)) { final m? => _deviceOf(m), _ => null };

OtherDevice? _deviceOf(Map m) => switch (m) {
      {'name': final String name, 'public': final String public} when name.trim().isNotEmpty && RegExp(r'^0[23][0-9a-f]{64}$').hasMatch(public) =>
        (name: deviceName(name), public: public),
      _ => null,
    };

Map? _json(Uint8List data) {
  try {
    final m = jsonDecode(utf8.decode(data));
    return m is Map ? m : null;
  } on FormatException {
    return null;
  }
}

Future<R> _run<A, R>(R Function(A) f, A arg) => Isolate.run(() => f(arg));

String _publicOf(Uint8List secret) => DeviceKey(secret).public;
Uint8List _sealFor((Uint8List, String, Uint8List) a) => DeviceKey(a.$1).shared(a.$2).seal(a.$3, _what);
Uint8List? _openFrom((Uint8List, String, Uint8List) a) => DeviceKey(a.$1).shared(a.$2).open(a.$3, _what);
