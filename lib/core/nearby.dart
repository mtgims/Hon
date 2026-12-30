import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'sync_keys.dart';
import 'work.dart';

/// Where a device listens on the home network.
typedef Address = ({String host, int port});

/// Devices with the same key find each other on the network they share and talk directly, sealed,
/// with nobody in between.
///
/// On the wire everything is a frame: its length (4 bytes, big endian) and that many bytes. The one
/// connected to sends 32 random bytes; the other answers 32 of its own and its sealed greeting; the
/// first greets back. What's sealed names both random numbers, the direction and its place in the
/// row, so nothing can be sent again, elsewhere or in another order. Who has no key learns only that
/// something listens here.
class Nearby {
  Nearby({bool? listens, this.listenOn = ports, Future<List<String>> Function()? networks}) : listens = listens ?? (Platform.isAndroid || Platform.isIOS || Platform.isLinux),
        networks = networks ?? home;

  /// Windows asks the user about a program that listens, and macOS wants an entitlement: there Hon
  /// only connects.
  final bool listens;

  /// The first that's free is used: another Hon may run beside this one. Others are searched for on
  /// the same.
  final List<int> listenOn;
  static const ports = [47813, 47814, 47815];

  /// This device's own addresses on home networks.
  final Future<List<String>> Function() networks;

  /// How [networks] are found unless given; tests keep off the network they run on.
  static Future<List<String>> Function() home = homeNetworks;

  /// Which addresses are a home network's.
  static bool Function(String host) atHome = isPrivate;

  static const _connect = Duration(seconds: 5), _knock = Duration(seconds: 1), _greet = Duration(seconds: 5);
  static const _mostStrangers = 8;

  final _doors = <Door>[];
  ServerSocket? _server;
  Future<void>? _starting;

  /// The last one that listened, until its port is free again.
  Future<void> _closing = Future.value();
  var _strangers = 0;
  final _alive = <String>{};

  /// Lets in who comes with one of [door]'s keys, until [leave].
  Future<void> open(Door door) async {
    _doors.add(door);
    if (listens) await (_starting ??= _listen());
  }

  void leave(Door door) {
    _doors.remove(door);
    if (_doors.isNotEmpty) return;
    _hush();
    _starting = null;
  }

  /// Listens anew: a system that put Hon to sleep may have closed what listened.
  Future<void> refresh() async {
    if (!listens || _doors.isEmpty) return;
    await _starting;
    _hush();
    await (_starting = _listen());
  }

  void _hush() {
    if (_server case final s?) _closing = s.close().then((_) {}, onError: (_) {});
    _server = null;
  }

  Future<void> _listen() async {
    await _closing;
    for (final p in listenOn) {
      try {
        final s = await ServerSocket.bind(InternetAddress.anyIPv4, p);
        if (_doors.isEmpty) {
          _closing = s.close().then((_) {}, onError: (_) {});
          return;
        }
        _server = s..listen((c) => unawaited(_came(c)), onError: (Object _) {});
        return;
      } on SocketException {
        // Taken: the next one.
      }
    }
  }

  /// Where others can reach this device; none when it doesn't listen or has no home network.
  Future<List<Address>> addresses() async {
    await _starting;
    final port = _server?.port;
    return [if (port != null) for (final host in await networks()) (host: host, port: port)];
  }

  Future<void> _came(Socket s) async {
    if (_strangers >= _mostStrangers) return s.destroy();
    _strangers++;
    final w = _Wire(s);
    NearPeer? peer;
    Door? door;
    var which = 0;
    try {
      await Awake.within(() async {
        final mine = randomBytes(32);
        await w.write(mine);
        final first = await w.read(_Wire.mostGreeting);
        if (first.length <= 32) throw const FormatException('Not a greeting');
        final theirs = Uint8List.sublistView(first, 0, 32), sealed = Uint8List.sublistView(first, 32);
        for (final d in _doors) {
          for (final (i, key) in d.keys().indexed) {
            final p = NearPeer._(w, key, _hex(mine) + _hex(theirs), called: false);
            final j = _json(key.open(sealed, p._what(true, 0)));
            if (j == null) continue;
            p._in = 1;
            p.hello = j;
            await p.send(await d.hello());
            (peer, door, which) = (p, d, i);
            return;
          }
        }
        throw const FormatException('Not one of ours');
      }(), _greet);
    } on Object {
      w.close();
      return;
    } finally {
      _strangers--;
    }
    if (!_doors.contains(door)) return w.close();
    door!.onPeer(peer!, which);
    peer!._start();
  }

  /// Connects to whoever listens at [to], with the first of [door]'s keys it knows. Whether it did.
  Future<bool> call(Door door, Address to, {Duration within = _connect}) async {
    for (final (i, key) in door.keys().indexed) {
      final Socket s;
      try {
        s = await _dial(to, within);
        _alive.add(to.host);
      } on SocketException catch (e) {
        if (_refused.contains(e.osError?.errorCode)) _alive.add(to.host);
        return false;
      } on TimeoutException {
        _alive.remove(to.host);
        return false;
      }
      final w = _Wire(s);
      try {
        final peer = await Awake.within(() async {
          final theirs = await w.read(32), mine = randomBytes(32);
          final p = NearPeer._(w, key, _hex(theirs) + _hex(mine), called: true);
          await w.write(Uint8List.fromList([...mine, ...key.seal(_bytes(await door.hello()), p._what(true, 0))]));
          p._out = 1;
          final j = _json(key.open(await w.read(_Wire.mostGreeting), p._what(false, 0)));
          if (j == null) throw const FormatException('Not one of ours');
          p._in = 1;
          return p..hello = j;
        }(), _greet);
        if (!_doors.contains(door)) {
          w.close();
          return false;
        }
        peer.address = to;
        door.onPeer(peer, i);
        peer._start();
        return true;
      } on Object {
        // Another key's, or not Hon at all.
        w.close();
      }
    }
    return false;
  }

  // ECONNREFUSED on Linux and Android, Apple's systems, and Windows.
  static const _refused = {111, 61, 10061};

  static Future<Socket> _dial(Address to, Duration limit) async {
    final task = await Socket.startConnect(to.host, to.port);
    return Awake.within(task.socket, limit, onTimeout: () {
      unawaited(task.socket.then((s) => s.destroy(), onError: (_) {}));
      task.cancel();
      throw TimeoutException(null, limit);
    });
  }

  /// Tries every address of this device's home networks (254 each at most), those that answered
  /// before first, until [enough].
  Future<void> search(Door door, Stop stop, {required bool Function() enough}) async {
    final own = await stop.step(networks()), hosts = <String>{};
    for (final o in own) {
      final net = o.substring(0, o.lastIndexOf('.'));
      hosts.addAll([for (var i = 1; i < 255; i++) '$net.$i']);
    }
    hosts.removeAll(own);
    Future<void> knock(Iterable<String> at, int port) async {
      final some = Pool(32);
      await stop.step(Future.wait([
        for (final h in at) some.run(() async => stop.stopped || enough() || await call(door, (host: h, port: port), within: _knock)),
      ]));
    }

    await knock([...hosts.where(_alive.contains), ...hosts.where((h) => !_alive.contains(h))], listenOn.first);
    for (final p in listenOn.skip(1)) {
      await knock(hosts.where(_alive.contains).toList(), p);
    }
  }

  /// The addresses this device has on Wi-Fi or a cable: not a VPN's, a virtual machine's or the
  /// mobile network's, where others would be tried by [search].
  static Future<List<String>> homeNetworks() async {
    final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final i in all)
        if (Platform.isWindows ? !_notHomeWindows.hasMatch(i.name) : _home.hasMatch(i.name))
          for (final a in i.addresses)
            if (isPrivate(a.address)) a.address,
    ];
  }

  static final _home = RegExp(r'^(en|eth|wl|swlan|ap|br\d|bridge)');
  static final _notHomeWindows = RegExp('vEthernet|VPN|Mullvad|Tailscale|WireGuard|VirtualBox|VMware|Loopback', caseSensitive: false);
}

/// An address only devices on a network of one's own have.
bool isPrivate(String host) => switch (InternetAddress.tryParse(host)) {
      InternetAddress(type: InternetAddressType.IPv4, rawAddress: [final a, final b, _, _]) => a == 10 || (a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168),
      _ => false,
    };

/// `192.168.1.5` or `192.168.1.5:47814` as a person types it, or null. Only private addresses: Hon
/// calls no one on the internet this way.
Address? addressIn(String text) {
  final m = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?$').firstMatch(text.trim());
  if (m == null || !Nearby.atHome(m[1]!)) return null;
  final port = m[2] == null ? Nearby.ports.first : int.parse(m[2]!);
  return port > 0 && port < 65536 ? (host: m[1]!, port: port) : null;
}

String addressText(Address a) => a.port == Nearby.ports.first ? a.host : '${a.host}:${a.port}';

/// Who may come in: whoever has one of [keys], and what this device says to them.
class Door {
  Door({required this.keys, required this.hello, required this.onPeer});
  final List<SyncKey> Function() keys;
  final Future<Map<String, Object?>> Function() hello;

  /// Somebody came, or was reached, with the key at [which] of [keys]. Listen to it at once.
  final void Function(NearPeer peer, int which) onPeer;
}

/// A device talked to directly.
class NearPeer {
  NearPeer._(this._wire, this._key, this._row, {required this.called});
  final _Wire _wire;
  final SyncKey _key;
  final String _row;

  /// Whether this device called the other.
  final bool called;

  /// What the other said of itself.
  late final Map hello;

  /// Where it was reached, when [called].
  Address? address;
  String get host => _wire.host;

  void Function(Map message, Uint8List? body)? onMessage;
  void Function()? onClose;

  static const _ping = Duration(seconds: 20), _silence = Duration(seconds: 60), _write = Duration(seconds: 30);
  static const mostBody = 64 << 20;
  static const _piece = 64 << 10;

  var _in = 0, _out = 0;
  Future<void> _sending = Future.value();
  AwakeTimer? _pings, _silent;
  bool get open => !_wire.closed;

  String _what(bool fromCaller, int n) => 'near/$_row/${fromCaller ? 'c' : 's'}/$n';

  void _start() {
    if (!open) return _closed();
    _wire.onClose = _closed;
    _pings = Awake.periodic(_ping, () => unawaited(send(const {'ping': 1})));
    _hear();
    _wire.onBytes = _hear;
    unawaited(_read());
  }

  void _hear() {
    _silent?.cancel();
    _silent = Awake.timer(_silence, close);
  }

  Future<void> _read() async {
    try {
      while (open) {
        final j = _json(_key.open(await _wire.read(_Wire.mostFrame), _what(!called, _in++)));
        if (j == null) throw const FormatException('Not sealed for this');
        Uint8List? body;
        if (j['body'] case final int n) {
          if (n < 0 || n > mostBody ~/ _piece) throw const FormatException('Too much');
          final from = _in, sealed = <Uint8List>[];
          for (var i = 0; i < n; i++) {
            sealed.add(await _wire.read(_Wire.mostFrame));
          }
          _in += n;
          body = await _openAll(_key.bytes, sealed, [for (var i = 0; i < n; i++) _what(!called, from + i)]);
          if (body == null) throw const FormatException('Not sealed for this');
        }
        if (open && !j.containsKey('ping')) onMessage?.call(j, body);
      }
    } on Object {
      close();
    }
  }

  /// Sends [message], and [body] with it. Never throws: a connection that fails is closed.
  Future<void> send(Map<String, Object?> message, [Uint8List? body]) => _sending = _sending.then((_) async {
        try {
          if (!open) return;
          if (body != null && body.length > mostBody) throw ArgumentError('${body.length} bytes');
          final n = body == null ? 0 : (body.length + _piece - 1) ~/ _piece;
          await _writeOne(_key.seal(_bytes({...message, if (body != null) 'body': n}), _what(called, _out++)));
          if (body == null) return;
          final from = _out;
          _out += n;
          for (final f in await _sealAll(_key.bytes, body, [for (var i = 0; i < n; i++) _what(called, from + i)])) {
            await _writeOne(f);
          }
        } on Object {
          close();
        }
      });

  Future<void> _writeOne(Uint8List frame) => Awake.within(_wire.write(frame), _write);

  void close() => _wire.close();

  /// Once the other hung up, or a moment later: what was sent last must still arrive.
  void closeSoon() => Awake.timer(const Duration(seconds: 5), close);

  void _closed() {
    _pings?.cancel();
    _silent?.cancel();
    final f = onClose;
    onClose = null;
    f?.call();
  }

  static Future<List<Uint8List>> _sealAll(Uint8List key, Uint8List body, List<String> whats) => Isolate.run(() {
        final k = SyncKey(key);
        return [for (final (i, w) in whats.indexed) k.seal(Uint8List.sublistView(body, i * _piece, min((i + 1) * _piece, body.length)), w)];
      });

  static Future<Uint8List?> _openAll(Uint8List key, List<Uint8List> sealed, List<String> whats) => Isolate.run(() {
        final k = SyncKey(key), out = BytesBuilder(copy: false);
        for (final (i, s) in sealed.indexed) {
          final b = k.open(s, whats[i]);
          if (b == null) return null;
          out.add(b);
        }
        return out.takeBytes();
      });
}

class _Wire {
  _Wire(this._s) : host = _s.remoteAddress.address {
    _s.setOption(SocketOption.tcpNoDelay, true);
    _s.done.then((_) => close(), onError: (Object _) => close());
  }
  final Socket _s;
  final String host;
  late final _chunks = StreamIterator(_s);
  var _have = Uint8List(0);
  var closed = false;
  void Function()? onBytes, onClose;

  static const mostGreeting = 4 << 10, mostFrame = 80 << 10;

  Future<Uint8List> _take(int n) async {
    final b = BytesBuilder(copy: false);
    while (true) {
      final part = min(n - b.length, _have.length);
      b.add(Uint8List.sublistView(_have, 0, part));
      _have = Uint8List.sublistView(_have, part);
      if (b.length == n) return b.takeBytes();
      if (closed || !await _chunks.moveNext()) throw const SocketException.closed();
      _have = _chunks.current;
      onBytes?.call();
    }
  }

  Future<Uint8List> read(int most) async {
    final n = ByteData.sublistView(await _take(4)).getUint32(0);
    if (n > most) throw const FormatException('Too much');
    return _take(n);
  }

  Future<void> write(Uint8List frame) {
    if (closed) throw const SocketException.closed();
    _s
      ..add((ByteData(4)..setUint32(0, frame.length)).buffer.asUint8List())
      ..add(frame);
    return _s.flush();
  }

  void close() {
    if (closed) return;
    closed = true;
    _s.destroy();
    onClose?.call();
  }
}

Uint8List _bytes(Map j) => utf8.encode(jsonEncode(j));

Map? _json(Uint8List? data) {
  if (data == null) return null;
  try {
    final j = jsonDecode(utf8.decode(data));
    return j is Map ? j : null;
  } on FormatException {
    return null;
  }
}

String _hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
