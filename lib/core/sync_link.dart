import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:flutter/foundation.dart';

import 'linking.dart';
import 'relays.dart';
import 'store.dart';
import 'sync.dart';
import 'sync_keys.dart';
import 'work.dart';

/// Another linked device: when it last left something, and with [removes] how many titles its
/// changes would take away here, which wait for the user ([SyncLink.answer]). [getting]: its first
/// changes are on their way.
typedef LinkedDevice = ({String public, String name, DateTime? at, int? removes, bool getting});

/// How long things wait: [quiet] after the last change here before it's left for the others,
/// [most] when changes keep coming, [echo] after changes that came from another device, [again]
/// when something couldn't be fetched or left (doubled each time, up to 32 times that), [first] for
/// a device just linked to leave something before it counts as silent.
typedef SyncTimes = ({Duration quiet, Duration most, Duration echo, Duration again, Duration first});

/// Carries [Sync]'s changes between linked devices, over what they leave in a [Room].
///
/// Each device leaves only its own: everything it has ("full") and what changed since ("tail"),
/// each in pieces and in two places by turns, then a notice that says which to read. So what the
/// last notice names stays whole while the next is on its way. Others read only what they don't
/// have: the tail, or both when they last read before the full one was made.
class SyncLink extends ChangeNotifier {
  SyncLink({required this.sync, required this.file, required this._keys, required this.name, required this.rooms, required this.onKeys, this.beforeJoin,
      this.times = (quiet: const Duration(seconds: 5), most: const Duration(minutes: 1), echo: const Duration(seconds: 30), again: const Duration(seconds: 10), first: const Duration(minutes: 5))});

  final Sync sync;
  final JsonFile file;
  final Rooms rooms;
  final SyncTimes times;

  /// The keys changed because a device was removed; null: this one was.
  final Future<void> Function(SyncKeys? keys) onKeys;

  /// Before the first changes of the others come in.
  final Future<void> Function()? beforeJoin;

  /// What the others call this device.
  String name;
  SyncKeys _keys;
  SyncKeys get keys => _keys;

  /// Why nothing goes through right now: [RelaysFailed], [WrongClock], [LinkLost]… Null when fine.
  Object? failure;

  /// When this device last left what it has.
  DateTime? get leftAt => _mine == null ? null : DateTime.fromMillisecondsSinceEpoch(_mine!.at);

  List<LinkedDevice> get devices => [
        for (final MapEntry(key: public, value: o) in _others.entries)
          (public: public, name: o.name, at: o.at == 0 ? null : DateTime.fromMillisecondsSinceEpoch(o.at), removes: _refused[public]?.removes, getting: o.run.isEmpty && !_refused.containsKey(public) && (o.at != 0 || (_met[public]?.isActive ?? false))),
      ];

  static const _keepFor = Duration(days: 3), _mostPieces = 1000, _smallTail = 64 << 10;

  final _stop = Stop();
  Room? _room;
  var _ready = false, _joined = true, _taking = false;
  _Mine? _mine;
  final _others = <String, _Other>{};
  final _met = <String, AwakeTimer>{};
  final _notices = <String, _Notice>{};
  final _moves = <String, Map>{};
  final _refused = <String, ({int upTo, int removes})>{};
  final _answers = <String, bool>{};

  /// Which relays kept each thing [_mine] is made of.
  final _keptBy = <String, Set<String>>{};

  late final String _me;

  /// Starts. [joining]: this device was just linked, and takes what [host] and the others have
  /// before it leaves its own.
  Future<void> open({bool joining = false, OtherDevice? host}) async {
    _me = await _stop.step(_run(_publicOf, _keys.device.secret));
    _read(await _stop.step(file.read()));
    if (joining) _joined = false;
    if (host != null) meet(host);
    if (!await _stop.step(sync.on)) await _stop.step(sync.start());
    sync.shelf.db.onChange.add(_changed);
    _enter();
    // Relays promise nothing: what's there is left again now and then, also if Hon stays open.
    _refresh = Awake.periodic(const Duration(hours: 1), () => _leaveIn(Duration.zero, onlyOld: true));
  }

  AwakeTimer? _refresh;

  /// Meets the others again over new connections: the old ones may be dead, or the relays others.
  void enter() {
    if (_stop.stopped || _room == null) return;
    _room!.close();
    _enter();
  }

  void _enter() {
    _ready = false;
    _notices.clear();
    _moves.clear();
    _room = rooms(_keys.shared, _heard, onReady: () {
      _ready = true;
      _leave = true;
      _soon();
    })
      ..open();
  }

  /// A device that was just linked, before it left anything.
  void meet(OtherDevice d) {
    _others.putIfAbsent(d.public, () => _Other(d.name));
    _met[d.public]?.cancel();
    _met[d.public] = Awake.timer(times.first, notifyListeners);
    _save();
    notifyListeners();
  }

  void _heard(Left l) {
    final j = _json(l.data);
    if (j == null) return;
    if (l.name.startsWith('moved/')) {
      _moves[l.name.substring(6)] = j;
    } else if (l.name.startsWith('is/')) {
      final public = l.name.substring(3), n = _Notice.of(j);
      if (public == _me) return _room!.after(l.at);
      if (n == null) return;
      _notices[public] = n;
    }
    if (_ready) _soon();
  }

  // ---------------------------------------------------------------- when

  AwakeTimer? _next, _due, _latest;
  var _working = false, _again = false, _leave = false, _failures = 0;
  Completer<void>? _idle;

  void _changed() {
    if (_taking || _stop.stopped) return;
    _due?.cancel();
    _due = Awake.timer(times.quiet, () => _leaveIn(Duration.zero));
    if (!(_latest?.isActive ?? false)) _latest = Awake.timer(times.most, () => _leaveIn(Duration.zero));
  }

  void _leaveIn(Duration d, {bool onlyOld = false}) {
    if (onlyOld && _mine != null && !_mine!.old) return;
    if (d > Duration.zero) {
      if (!(_due?.isActive ?? false)) _due = Awake.timer(d, () => _leaveIn(Duration.zero));
      return;
    }
    _due?.cancel();
    _latest?.cancel();
    _leave = true;
    _soon();
  }

  void _soon() => unawaited(_work());

  /// Takes and leaves everything there is now: when the user asks, or on leaving Hon.
  Future<void> now() async {
    if (_stop.stopped || !_ready) return;
    _leaveIn(Duration.zero);
    await _idle?.future;
  }

  Future<void> _work() async {
    if (_working) {
      _again = true;
      return;
    }
    if (_stop.stopped || !_ready) return;
    _working = true;
    final idle = _idle = Completer<void>();
    _next?.cancel();
    final before = failure;
    try {
      do {
        _again = false;
        await _follow();
        var whole = true;
        for (final MapEntry(key: public, :value) in {..._notices}.entries) {
          whole = await _take(public, value) && whole;
        }
        if (_leave && _joined) {
          _leave = false;
          try {
            await _leaveMine();
          } on Object {
            _leave = true;
            rethrow;
          }
        }
        failure = null;
        whole ? _failures = 0 : _tryAgain();
      } while (_again && !_stop.stopped);
    } on Stopped {
      // Nothing to say: it was closed.
    } on Object catch (e) {
      if (!_stop.stopped) {
        failure = e;
        if (e is! LinkLost) _tryAgain();
      }
    } finally {
      _working = false;
      idle.complete();
      if (!_stop.stopped) {
        if (!identical(before, failure)) notifyListeners();
        // Heard while it failed.
        if (_again && failure == null) _soon();
      }
    }
  }

  void _tryAgain() {
    _next?.cancel();
    _next = Awake.timer(times.again * (1 << min(_failures++, 5)), _soon);
  }

  // ---------------------------------------------------------------- theirs

  /// False when it isn't all there yet: relays may get the notice first, or have lost a piece.
  Future<bool> _take(String public, _Notice n) async {
    final o = _others.putIfAbsent(public, () => _Other(n.name));
    if (o.name != n.name || o.at != n.at) {
      o
        ..name = n.name
        ..at = n.at;
      _save();
      notifyListeners();
    }
    if (o.run == n.run && o.upTo >= n.upTo) return true;
    if (_refused[public]?.upTo == n.upTo && !_answers.containsKey(public)) return true;
    for (final (part, upTo) in [
      if (o.run != n.run || o.upTo < n.full.upTo) (n.full, n.full.upTo),
      if (n.tail case final t?) (t, n.upTo),
    ]) {
      final bytes = await _fetch(public, part);
      if (bytes == null) return false;
      if (!_joined) await _stop.step(beforeJoin?.call() ?? Future<void>.value());
      final Taken t;
      _taking = true;
      try {
        t = await sync.take(bytes, joining: !_joined, removals: _answers[public] == true, keep: _answers[public] == false);
      } finally {
        _taking = false;
      }
      _stop.check();
      if (t.refused) {
        _refused[public] = (upTo: n.upTo, removes: t.removed);
        notifyListeners();
        return true;
      }
      o
        ..run = n.run
        ..upTo = upTo;
      _save();
      // The others hear of it from the device it came from; this is for one that can't reach it.
      _leaveIn(times.echo);
    }
    if (!_joined) {
      _joined = true;
      _leave = true;
      _save();
    }
    _refused.remove(public);
    _answers.remove(public);
    notifyListeners();
    return true;
  }

  static List<String> _names(String public, _Part part) => [for (var i = 0; i < part.pieces; i++) '$public/${part.place}/$i'];

  Future<Uint8List?> _fetch(String public, _Part part) async {
    final names = _names(public, part);
    final found = await _stop.step(_room!.fetch(names));
    if (names.any((n) => !found.containsKey(n))) return null;
    return _stop.step(_run(_joinPieces, ([for (final n in names) found[n]!], part.hash)));
  }

  /// Whether what a device's changes take away here ([LinkedDevice.removes]) goes, or stays and
  /// comes back there.
  void answer(String public, {required bool remove}) {
    _answers[public] = remove;
    _soon();
  }

  // ---------------------------------------------------------------- this one's

  /// Whether some of [names] is on none of the relays in use: they aren't those it was left on.
  bool _gone(Iterable<String> names) {
    final using = _room!.inUse.toSet();
    return using.isNotEmpty && names.any((n) => using.intersection(_keptBy[n] ?? const {}).isEmpty);
  }

  Future<void> _leaveOne(String name, Uint8List data, {bool notice = false}) =>
      _room!.leave(name, data, notice: notice, onKept: (_keptBy[name] = {}).add);

  Future<void> _leaveMine() async {
    final (:device, :last) = await _stop.step(sync.place());
    var m = _mine;
    // Another file than the one it left things from, or an older copy of it: what it counts by
    // starts over, and so must who reads it.
    if (m != null && (m.sync != device || last < m.upTo)) m = null;
    var gone = false, fullGone = false;
    if (m != null) {
      fullGone = _gone(_names(_me, m.full));
      gone = fullGone || _gone(['is/$_me', if (m.tail case final t?) ..._names(_me, t)]);
      if (gone && !_room!.settled) {
        gone = fullGone = false;
        _leaveIn(times.again);
      }
    }
    if (m != null && !m.old && !gone && m.upTo == last && m.name == name) return;
    final at = DateTime.now().millisecondsSinceEpoch;
    var full = m?.full, tail = m?.tail;
    var upTo = m?.upTo ?? 0;
    if (m == null || m.old || gone || m.upTo != last) {
      ({Uint8List bytes, int upTo})? since;
      if (m != null && !m.old && !fullGone) {
        final some = await _stop.step(sync.changes(since: m.full.upTo));
        if (some.bytes.length <= max(_smallTail, m.full.size ~/ 3)) since = some;
      }
      if (since == null) {
        final all = await _stop.step(sync.changes());
        full = await _put(all.bytes, full?.place == 'fa' ? 'fb' : 'fa', all.upTo);
        tail = null;
        upTo = all.upTo;
      } else {
        tail = await _put(since.bytes, m!.lastTail == 'ta' ? 'tb' : 'ta', since.upTo);
        upTo = since.upTo;
      }
    }
    final next = _Mine(sync: device, run: m?.run ?? _newRun(), name: name, at: at, upTo: upTo, full: full!, tail: tail, lastTail: tail?.place ?? m?.lastTail ?? '');
    await _stop.step(_leaveOne('is/$_me', _bytes(next.notice), notice: true));
    _mine = next;
    final names = {'is/$_me', ..._names(_me, full), if (tail != null) ..._names(_me, tail)};
    _keptBy.removeWhere((n, _) => !names.contains(n));
    _save();
    notifyListeners();
  }

  Future<_Part> _put(Uint8List bytes, String place, int upTo) async {
    final (:pieces, :hash) = await _stop.step(_run(_pieces, bytes));
    if (pieces.length > _mostPieces) throw StateError('${bytes.length} bytes are too many to sync');
    final some = Pool(4);
    await _stop.step(Future.wait([
      for (final (i, p) in pieces.indexed) some.run(() => _leaveOne('$_me/$place/$i', p), stop: _stop),
    ]));
    return _Part(place: place, pieces: pieces.length, hash: hash, size: bytes.length, upTo: upTo);
  }

  /// What the others call this one from now on.
  void rename(String to) {
    name = to;
    _leaveIn(Duration.zero);
  }

  // ---------------------------------------------------------------- a device removed

  /// The others, and this one, go on with a new key that [public] doesn't get. It keeps what it
  /// has. Throws [RelaysFailed] when no relay could be told: nothing changed then.
  Future<void> remove(String public) async {
    final to = [_me, ..._others.keys.where((k) => k != public)];
    final j = await _stop.step(_run(_moved, (_keys.device.secret, SyncKey.random().bytes, to)));
    await _stop.step(_room!.leave('moved/$_me', _bytes(j), notice: true));
    _moves[_me] = j;
    _soon();
    await _idle?.future;
  }

  /// Goes where the others went, if one of them removed a device.
  Future<void> _follow() async {
    if (_moves.isEmpty) return;
    // One of two may be by the device that was removed, and there's no telling which.
    if (_moves.length > 1) throw const LinkLost();
    final MapEntry(key: by, value: j) = _moves.entries.single;
    final keys = j['keys'];
    if (keys is! Map) return;
    final mine = keys[_me];
    if (mine == null) {
      close();
      await onKeys(null);
      throw const Stopped();
    }
    final shared = mine is String ? await _stop.step(_run(_movedTo, (_keys.device.secret, by, mine))) : null;
    if (shared == null) throw const LinkLost();
    final next = SyncKeys(SyncKey(shared), _keys.device);
    await onKeys(next);
    _stop.check();
    _room!.close();
    _keys = next;
    _others.removeWhere((k, _) => !keys.containsKey(k));
    _refused.removeWhere((k, _) => !keys.containsKey(k));
    _mine = null;
    _keptBy.clear();
    _save();
    notifyListeners();
    _enter();
    throw const Stopped();
  }

  // ---------------------------------------------------------------- kept

  void _read(Object? j) {
    if (j is! Map || j['me'] != _me) return;
    _joined = j['joined'] != false;
    _mine = _Mine.of(j['mine']);
    if (j['keptBy'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        if (value is List) _keptBy['$key'] = {...value.whereType<String>()};
      }
    }
    if (j['others'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        if (value case {'name': final String name, 'at': final int at, 'run': final String run, 'upTo': final int upTo}) {
          _others['$key'] = _Other(name)
            ..at = at
            ..run = run
            ..upTo = upTo;
        }
      }
    }
  }

  void _save() => file.schedule(() => {
        'me': _me,
        'joined': _joined,
        'mine': ?_mine?.json,
        'keptBy': {for (final MapEntry(:key, :value) in _keptBy.entries) key: [...value]},
        'others': {
          for (final MapEntry(:key, :value) in _others.entries) key: {'name': value.name, 'at': value.at, 'run': value.run, 'upTo': value.upTo},
        },
      });

  /// Stops; the devices stay linked.
  void close() {
    if (_stop.stopped) return;
    _stop.stop();
    sync.shelf.db.onChange.remove(_changed);
    for (final t in [_next, _due, _latest, _refresh, ..._met.values]) {
      t?.cancel();
    }
    _room?.close();
  }

  @override
  void dispose() {
    close();
    super.dispose();
  }
}

/// This device can't tell which key the others went on with: it has to be linked again.
class LinkLost implements Exception {
  const LinkLost();
}

class _Other {
  _Other(this.name);
  String name, run = '';
  int at = 0, upTo = 0;
}

/// Something in [pieces] at [place], [size] bytes in all, with everything up to [upTo].
class _Part {
  const _Part({required this.place, required this.pieces, required this.hash, required this.upTo, this.size = 0});
  final String place, hash;
  final int pieces, size, upTo;

  static _Part? of(Object? j) => switch (j) {
        {'place': final String place, 'pieces': final int pieces, 'hash': final String hash, 'upTo': final int upTo, 'size': final int size}
            when pieces > 0 && pieces <= SyncLink._mostPieces && RegExp(r'^[ft][ab]$').hasMatch(place) =>
          _Part(place: place, pieces: pieces, hash: hash, upTo: upTo, size: size),
        _ => null,
      };
  Map<String, Object> get json => {'place': place, 'pieces': pieces, 'hash': hash, 'upTo': upTo, 'size': size};
}

/// What a device says it left. [run] is another when what it counts [upTo] by started over.
class _Notice {
  const _Notice({required this.name, required this.at, required this.run, required this.upTo, required this.full, this.tail});
  final String name, run;
  final int at, upTo;
  final _Part full;
  final _Part? tail;

  static _Notice? of(Map j) {
    final full = _Part.of(j['full']), tail = _Part.of(j['tail']);
    if (full == null || (tail == null && j['tail'] != null)) return null;
    return switch (j) {
      {'name': final String name, 'at': final int at, 'run': final String run, 'upTo': final int upTo} =>
        _Notice(name: deviceName(name), at: at, run: run, upTo: upTo, full: full, tail: tail),
      _ => null,
    };
  }
}

/// What this device left last.
class _Mine {
  const _Mine({required this.sync, required this.run, required this.name, required this.at, required this.upTo, required this.full, required this.tail, required this.lastTail});
  final String sync, run, name, lastTail;
  final int at, upTo;
  final _Part full;
  final _Part? tail;

  // A clock put back counts too.
  bool get old => DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)).abs() > SyncLink._keepFor;

  Map<String, Object> get notice => {'v': 1, 'name': name, 'at': at, 'run': run, 'upTo': upTo, 'full': full.json, 'tail': ?tail?.json};
  Map<String, Object> get json => {...notice, 'sync': sync, 'lastTail': lastTail};

  static _Mine? of(Object? j) {
    if (j case {'sync': final String sync, 'lastTail': final String lastTail}) {
      final n = _Notice.of(j);
      if (n != null) return _Mine(sync: sync, run: n.run, name: n.name, at: n.at, upTo: n.upTo, full: n.full, tail: n.tail, lastTail: lastTail);
    }
    return null;
  }
}

String _newRun() => base64Url.encode(randomBytes(9));
Uint8List _bytes(Map j) => utf8.encode(jsonEncode(j));

Map? _json(Uint8List data) {
  try {
    final j = jsonDecode(utf8.decode(data));
    return j is Map ? j : null;
  } on FormatException {
    return null;
  }
}

// ---------------------------------------------------------------- off the UI's isolate

Future<R> _run<A, R>(R Function(A) f, A arg) => Isolate.run(() => f(arg));

String _publicOf(Uint8List secret) => DeviceKey(secret).public;

({List<Uint8List> pieces, String hash}) _pieces(Uint8List b) => (
      pieces: [for (var i = 0; i < b.length; i += Room.mostBytes) Uint8List.sublistView(b, i, min(i + Room.mostBytes, b.length))],
      hash: '${sha256.convert(b)}',
    );

/// Null when they aren't all of the same: one was replaced while they were read.
Uint8List? _joinPieces((List<Uint8List>, String) a) {
  final b = Uint8List.fromList([for (final p in a.$1) ...p]);
  return '${sha256.convert(b)}' == a.$2 ? b : null;
}

const _moves = 'moved';

Map<String, Object> _moved((Uint8List, Uint8List, List<String>) a) {
  final device = DeviceKey(a.$1);
  return {'v': 1, 'keys': {for (final to in a.$3) to: base64.encode(device.shared(to).seal(a.$2, _moves))}};
}

Uint8List? _movedTo((Uint8List, String, String) a) {
  try {
    final key = DeviceKey(a.$1).shared(a.$2).open(base64.decode(a.$3), _moves);
    return key?.length == 32 ? key : null;
  } on FormatException {
    return null;
  }
}
