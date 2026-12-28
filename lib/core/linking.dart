import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'nearby.dart';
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

  /// No relay works, and the other device isn't on this network.
  notFound,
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
  LinkOffer(this._rooms, {required this.name, required this.keys, this.nearby}) {
    _limit = Awake.timer(linkTime, () => _fail(const LinkFailed(LinkProblem.expired)));
    _guest.future.ignore();
    unawaited(_open());
  }

  final Rooms _rooms;
  final Nearby? nearby;
  final String name;
  final SyncKeys keys;
  final code = LinkCode.random();
  late final AwakeTimer _limit;
  final _guest = Completer<OtherDevice>();
  _Meeting? _meeting;
  var _closed = false;

  /// Throws [LinkFailed] when the time is up, [Stopped] when closed.
  Future<OtherDevice> get guest => _guest.future;

  Future<void> _open() async {
    final key = await code.key();
    if (_closed) return;
    _meeting = _Meeting(key, _rooms, nearby, _heard);
    _addresses.complete([for (final a in await nearby?.addresses() ?? const <Address>[]) addressText(a)]);
  }

  /// Where this device can be reached directly.
  Future<List<String>> get addresses => _addresses.future;
  final _addresses = Completer<List<String>>();

  /// Looks for the other device at [address]. Whether it's there, with this code.
  Future<bool> reach(Address address) async => await _meeting?.reach(address) ?? false;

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
    final meeting = _meeting;
    if (_closed || meeting == null) throw const Stopped();
    await meeting.leave(_answers, utf8.encode(jsonEncode(a)), known: true);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _limit.cancel();
    _meeting?.close();
    _fail(const Stopped());
  }
}

/// The device the [code] is entered on: asks to be let in as [name] and waits for the answer.
/// The other is looked for on the relays and [nearby], there [at] these addresses first; [onReach]
/// gets what looks for it at one more. Throws [LinkFailed], [RelaysFailed] or [Stopped].
Future<({SyncKeys keys, OtherDevice host})> joinWith(LinkCode code, Rooms rooms,
    {required String name, required Stop stop, Nearby? nearby, List<Address> at = const [], void Function(Future<bool> Function(Address))? onReach}) async {
  final device = DeviceKey.random(), answer = Completer<Map>();
  final key = await stop.step(code.key());
  final meeting = _Meeting(key, rooms, nearby, (l) {
    if (l.name != _answers || answer.isCompleted) return;
    if (_json(l.data) case final a?) answer.complete(a);
  }, at: at);
  onReach?.call(meeting.reach);
  try {
    final public = await stop.step(_run(_publicOf, device.secret));
    await stop.within(meeting.leave(_asks, utf8.encode(jsonEncode({'name': name, 'public': public}))), linkTime);
    final a = await stop.within(answer.future, linkTime, onTimeout: () => throw const LinkFailed(LinkProblem.expired));
    if (a['to'] != public) throw const LinkFailed(LinkProblem.used);
    if (a['no'] == true) throw const LinkFailed(LinkProblem.refused);
    final host = _deviceOf(a), sealed = a['key'];
    if (host == null || sealed is! String) throw const FormatException('Not an answer');
    final shared = await stop.step(_run(_openFrom, (device.secret, host.public, base64.decode(sealed))));
    if (shared == null) throw const FormatException('Not an answer');
    return (keys: SyncKeys(SyncKey(shared), device), host: host);
  } finally {
    meeting.close();
  }
}

/// Where two devices with a code meet: on the relays and directly, whichever works.
class _Meeting {
  _Meeting(SyncKey key, Rooms rooms, this._nearby, this._heard, {List<Address> at = const []}) : _room = rooms(key, _heard) {
    _room.open();
    _door = Door(keys: () => [key], hello: () async => const {}, onPeer: _came);
    if (_nearby != null) unawaited(_look(at));
  }
  final Room _room;
  final Nearby? _nearby;
  final void Function(Left) _heard;
  late final Door _door;
  final _peers = <NearPeer>{};
  final _said = <String, Uint8List>{};
  final _stop = Stop();
  var _looked = 0;
  static const _looks = 3;
  Completer<void> _met = Completer();

  void _came(NearPeer p, int _) {
    if (_stop.stopped) return p.close();
    _peers.add(p);
    p
      ..onClose = (() => _peers.remove(p))
      ..onMessage = (m, _) {
        if (m case {'name': final String name, 'data': final String data}) {
          try {
            _heard((name: name, data: base64.decode(data), at: 0));
          } on FormatException {
            p.close();
          }
        }
      };
    for (final MapEntry(key: name, value: data) in _said.entries) {
      unawaited(p.send({'name': name, 'data': base64.encode(data)}));
    }
    _met.complete();
    _met = Completer();
  }

  /// Again and again: the other may only be opening its page now.
  Future<void> _look(List<Address> at) async {
    try {
      await _stop.step(_nearby!.open(_door));
      while (true) {
        for (final a in at) {
          if (_peers.isEmpty) await _stop.step(_nearby.call(_door, a));
        }
        await _nearby.search(_door, _stop, enough: () => _peers.isNotEmpty);
        _looked++;
        await _stop.wait(const Duration(seconds: 4));
      }
    } on Stopped {
      // Closed.
    }
  }

  Future<bool> reach(Address a) async => _nearby != null && !_stop.stopped && await _nearby.call(_door, a);

  /// Done once a relay or the other device has it. [known]: the other was met already, so it isn't
  /// waited for when the relays fail.
  Future<void> leave(String name, Uint8List data, {bool known = false}) async {
    _said[name] = data;
    final met = _met.future, done = Completer<void>();
    unawaited(() async {
      try {
        await _room.leave(name, data, notice: true, keep: linkTime);
        if (!done.isCompleted) done.complete();
      } on RelaysFailed catch (e) {
        // The other may only be opening its page now, and is still looked for directly.
        while (!known && _nearby != null && _looked < _looks && !_stop.stopped && !done.isCompleted) {
          await Awake.within(met, const Duration(seconds: 1), onTimeout: () {});
          if (_peers.isNotEmpty) break;
        }
        if (done.isCompleted) return;
        if (_stop.stopped) return done.completeError(const Stopped());
        if (_peers.isNotEmpty) return done.complete();
        done.completeError(_nearby != null && (!known || _room.relays.isEmpty) ? const LinkFailed(LinkProblem.notFound) : e);
      } on Object catch (e) {
        if (!done.isCompleted) done.completeError(e);
      }
    }());
    unawaited(() async {
      await Future.wait([for (final p in [..._peers]) p.send({'name': name, 'data': base64.encode(data)})]);
      if (_peers.isEmpty) await met;
      if (!done.isCompleted) done.complete();
    }());
    return done.future;
  }

  void close() {
    if (_stop.stopped) return;
    _stop.stop();
    _room.close();
    _nearby?.leave(_door);
    for (final p in [..._peers]) {
      p.closeSoon();
    }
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
