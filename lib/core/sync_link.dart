import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:flutter/foundation.dart';

import 'linking.dart';
import 'nearby.dart';
import 'relays.dart';
import 'store.dart';
import 'sync.dart';
import 'sync_keys.dart';
import 'work.dart';

/// Another linked device: when it last left something, and with [removes] what its
/// changes would take away here, which waits for the user ([SyncLink.answer]). [getting]: its first
/// changes are on their way. [near]: talked to directly right now.
typedef LinkedDevice = ({String public, String name, DateTime? at, Removes? removes, bool getting, bool near});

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
///
/// Devices that are [Nearby] each other also talk directly: each says how far its changes go
/// ("has"), the other asks for what comes after what it read ("want"), and says when it has it
/// ("got"). Both ways count alike, so nothing is read twice, and either is enough.
class SyncLink extends ChangeNotifier {
  SyncLink({required this.sync, required this.file, required this._keys, required this.name, required this.rooms, required this.onKeys, this.beforeJoin, this.nearby,
      this.times = (quiet: const Duration(seconds: 5), most: const Duration(minutes: 1), echo: const Duration(seconds: 30), again: const Duration(seconds: 10), first: const Duration(minutes: 5))});

  final Sync sync;
  final JsonFile file;
  final Rooms rooms;
  final SyncTimes times;

  /// The keys changed because a device was removed; null: this one was.
  final Future<void> Function(SyncKeys? keys) onKeys;

  /// Before the first changes of the others come in.
  final Future<void> Function()? beforeJoin;

  /// How devices on the same network are reached; null when the user wants only relays.
  final Nearby? Function()? nearby;

  /// What the others call this device.
  String name;
  SyncKeys _keys;
  SyncKeys get keys => _keys;

  /// Why nothing goes through right now: [RelaysFailed], [WrongClock], [LinkLost]… Null when fine.
  Object? get failure {
    if (_nearFailure case final e?) return e;
    // With everyone here, relays that don't work are no trouble.
    if (_failure is RelaysFailed && _nears.isNotEmpty && _others.keys.every(_nears.containsKey)) return null;
    return _failure;
  }

  set failure(Object? e) => _failure = e;
  Object? _failure, _nearFailure;

  /// When this device last left what it has.
  DateTime? get leftAt => _mine == null ? null : DateTime.fromMillisecondsSinceEpoch(_mine!.at);

  List<LinkedDevice> get devices => [
        for (final MapEntry(key: public, value: o) in _others.entries)
          (public: public, name: o.name, at: o.at == 0 ? null : DateTime.fromMillisecondsSinceEpoch(o.at), removes: _refused[public]?.removes, getting: o.run.isEmpty && !_refused.containsKey(public) && (o.at != 0 || (_met[public]?.isActive ?? false)), near: _nears.containsKey(public)),
      ];

  static const _keepFor = Duration(days: 3), _mostPieces = 1000, _smallTail = 64 << 10;

  final _stop = Stop();
  Room? _room;
  var _ready = false, _joined = true, _taking = false;
  _Mine? _mine;
  _Count? _count;
  final _others = <String, _Other>{};
  final _met = <String, AwakeTimer>{};
  final _notices = <String, _Notice>{};
  final _moves = <String, Map>{};
  final _refused = <String, ({int upTo, Removes removes})>{};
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
    await _stop.step(sync.start());
    sync.shelf.db.onChange.add(_changed);
    _enter();
    _seeking = Awake.periodic(times.again * 3, () => unawaited(_seek()));
    // Relays promise nothing: what's there is left again now and then, also if Hon stays open.
    _refresh = Awake.periodic(const Duration(hours: 1), () => _leaveIn(Duration.zero, onlyOld: true));
  }

  AwakeTimer? _refresh, _seeking;

  /// Meets the others again over new connections: the old ones may be dead, or the relays others.
  void enter() {
    if (_stop.stopped || _room == null) return;
    _room!.close();
    _part();
    _enter(again: true);
  }

  void _enter({bool again = false}) {
    _ready = false;
    _notices.clear();
    _moves.clear();
    _room = rooms(_keys.shared, _heard, onReady: () {
      _ready = true;
      _leave = true;
      _soon();
    })
      ..open();
    if (nearby?.call() case final n?) {
      final d = Door(
        keys: () => [_keys.shared, ..._keys.old],
        hello: () async => {'me': _me, 'name': name, 'port': (await n.addresses()).firstOrNull?.port},
        onPeer: _came,
      );
      _door = (n, d);
      unawaited(n.open(d).then((_) => again ? n.refresh() : null).then((_) => _seek()));
    }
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
      if (_others[public] case final o?) o.said = n.addresses;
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
    unawaited(_talk(tell: true));
  }

  void _soon() => unawaited(_work());

  /// Takes and leaves everything there is now: when the user asks, or on leaving Hon.
  Future<void> now() async {
    if (_stop.stopped || (!_ready && _nears.isEmpty)) return;
    _leaveIn(Duration.zero);
    await Future.wait([?_idle?.future, _handed()]);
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
    Object? seen() => failure;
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
        _failure = null;
        if (_nears.isEmpty) _nearFailure = null;
        whole ? _failures = 0 : _tryAgain();
      } while (_again && !_stop.stopped);
    } on Stopped {
      // Nothing to say: it was closed.
    } on Object catch (e) {
      if (!_stop.stopped) {
        _failure = e;
        if (e is! LinkLost) _tryAgain();
      }
    } finally {
      _working = false;
      idle.complete();
      if (!_stop.stopped) {
        if (!identical(before, seen())) notifyListeners();
        // Heard while it failed.
        if (_again && _failure == null) _soon();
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
      if (!await _apply(public, bytes, run: n.run, upTo: upTo, of: n.upTo)) return true;
    }
    _tookAll(public);
    return true;
  }

  /// Takes [bytes] of a device's changes, all up to [upTo] of the [of] it has. False when they wait
  /// for the user.
  Future<bool> _apply(String public, Uint8List bytes, {required String run, required int upTo, required int of}) => _oneTaking.run(() async {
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
          _refused[public] = (upTo: of, removes: t.removes);
          notifyListeners();
          return false;
        }
        final o = _others[public];
        if (o != null && (o.run != run || o.upTo < upTo)) {
          o
            ..run = run
            ..upTo = upTo;
        }
        _save();
        // The others hear of it from the device it came from; this is for one that can't reach it.
        _leaveIn(times.echo);
        return true;
      }, stop: _stop);
  final _oneTaking = Pool(1);

  void _tookAll(String public) {
    if (!_joined) {
      _joined = true;
      _leave = true;
      _save();
      _leaveIn(Duration.zero);
    }
    _refused.remove(public);
    _answers.remove(public);
    notifyListeners();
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
    unawaited(_talk());
  }

  // ---------------------------------------------------------------- directly

  (Nearby, Door)? _door;
  final _nears = <String, _Near>{};
  var _talking = false, _talkAgain = false, _tell = false, _seekingNow = false;
  DateTime? _searched;
  static const _mostWait = Duration(minutes: 5), _handing = Duration(seconds: 3), _searchEvery = Duration(hours: 1);

  void _came(NearPeer p, int which) {
    final me = p.hello['me'];
    if (_stop.stopped || me is! String || me == _me || !RegExp(r'^0[23][0-9a-f]{64}$').hasMatch(me)) return p.close();
    if (which > 0) {
      // It was off when the others went on with another key.
      final id = _keyId(_keys.old[which - 1]);
      if (_moved[id] case final m?) unawaited(p.send({'moved': m}));
      return p.closeSoon();
    }
    if (_nears[me] case final had?) {
      // Both called at once: both keep the same one, that of the device whose name comes first.
      if (had.peer.called != p.called && p.called != (_me.compareTo(me) < 0)) return p.close();
      _nears.remove(me);
      had.peer
        ..onClose = null
        ..close();
      had.asked?.complete(null);
    }
    final o = _others.putIfAbsent(me, () => _Other('?')), near = _nears[me] = _Near(p);
    _named(o, p.hello['name']);
    if (p.address case final a?) {
      o.near = addressText(a);
    } else if (p.hello['port'] case final int port when addressIn('${p.host}:$port') != null) {
      o.near = '${p.host}:$port';
    }
    _save();
    p
      ..onMessage = ((m, body) => _told(me, near, m, body))
      ..onClose = () {
        near.asked?.complete(null);
        near.asked = null;
        if (!identical(_nears[me], near)) return;
        _nears.remove(me);
        if (!_stop.stopped) notifyListeners();
      };
    notifyListeners();
    unawaited(_talk(tell: true));
  }

  void _named(_Other o, Object? name) {
    if (name is String && name.trim().isNotEmpty) o.name = deviceName(name);
  }

  void _told(String public, _Near near, Map m, Uint8List? body) {
    switch (m) {
      case {'has': final int upTo, 'run': final String run}:
        near
          ..upTo = upTo
          ..run = run;
        if (_others[public] case final o? when m['name'] != o.name) {
          _named(o, m['name']);
          notifyListeners();
        }
        unawaited(_talk());
      case {'want': final int since, 'run': final String run}:
        unawaited(_give(near, since, run));
      case {'changes': final int upTo, 'run': final String run} when body != null:
        near.asked?.complete((run: run, upTo: upTo, bytes: body));
        near.asked = null;
      case {'got': final int upTo}:
        near.got = max(near.got, upTo);
        near.gone?.complete();
        near.gone = null;
      case {'moved': {'by': final String by, 'is': final Map j}}:
        _moves[by] = j;
        unawaited(_talk());
    }
  }

  Future<void> _give(_Near near, int since, String run) async {
    if (!_joined) return;
    try {
      final c = await _stop.step(_counted());
      final some = await _stop.step(sync.changes(since: run == c.run ? since : 0));
      await near.peer.send({'changes': some.upTo, 'run': c.run}, some.bytes);
    } on Stopped {
      // Closed.
    } on Object {
      near.peer.close();
    }
  }

  /// Takes what the devices here have, and with [tell] says what this one has.
  Future<void> _talk({bool tell = false}) async {
    _tell |= tell;
    if (_talking) {
      _talkAgain = true;
      return;
    }
    if (_stop.stopped || (_nears.isEmpty && _moves.isEmpty)) return;
    _talking = true;
    final before = failure;
    try {
      do {
        _talkAgain = false;
        await _follow();
        for (final MapEntry(key: public, value: near) in {..._nears}.entries) {
          await _takeNear(public, near);
        }
        if (_tell && _joined) {
          _tell = false;
          final c = await _stop.step(_counted());
          for (final n in _nears.values) {
            unawaited(n.peer.send({'has': c.last, 'run': c.run, 'name': name}));
          }
        }
      } while (_talkAgain && !_stop.stopped);
    } on Stopped {
      // Closed, or gone on with another key.
    } on Object catch (e) {
      if (e is LinkLost) _failure = e;
    } finally {
      _talking = false;
      if (!_stop.stopped && !identical(before, failure)) notifyListeners();
    }
  }

  Future<void> _takeNear(String public, _Near near) async {
    final o = _others[public];
    if (o == null || near.run.isEmpty || !near.peer.open) return;
    if (o.run != near.run || o.upTo < near.upTo) {
      if (_refused[public]?.upTo == near.upTo && !_answers.containsKey(public)) return;
      final asked = near.asked = Completer();
      unawaited(near.peer.send({'want': o.run == near.run ? o.upTo : 0, 'run': near.run}));
      final got = await _stop.within(asked.future, _mostWait, onTimeout: () => null);
      if (got == null) return near.peer.close();
      try {
        if (!await _apply(public, got.bytes, run: got.run, upTo: got.upTo, of: near.upTo)) return;
        _nearFailure = null;
      } on Stopped {
        rethrow;
      } on Object catch (e) {
        _nearFailure = e;
        near.peer.close();
        return;
      }
      o.at = DateTime.now().millisecondsSinceEpoch;
      _tookAll(public);
    }
    unawaited(near.peer.send({'got': o.upTo}));
  }

  /// Once the devices here have what this one has, or don't answer soon.
  Future<void> _handed() async {
    if (_nears.isEmpty || !_joined) return;
    final c = await _counted();
    await Future.wait([
      for (final n in _nears.values)
        if (n.got < c.last) Awake.within((n.gone ??= Completer()).future, _handing, onTimeout: () {}),
    ]);
  }

  bool get _allNear => _others.keys.every(_nears.containsKey);

  /// Calls the devices that aren't here where they may be.
  Future<void> _seek() async {
    final door = _door;
    if (door == null || _seekingNow || _stop.stopped || _allNear) return;
    _seekingNow = true;
    try {
      for (final MapEntry(key: public, value: o) in {..._others}.entries) {
        for (final a in {o.near, ...o.said}) {
          if (_nears.containsKey(public) || !identical(door, _door)) break;
          if (addressIn(a) case final to?) await _stop.step(door.$1.call(door.$2, to));
        }
      }
      final last = _searched;
      if (_room!.inUse.isEmpty && _room!.settled && (last == null || DateTime.now().difference(last).abs() > _searchEvery)) await _search(door);
    } on Stopped {
      // Closed.
    } finally {
      _seekingNow = false;
    }
  }

  Future<void> _search((Nearby, Door) door) async {
    _searched = DateTime.now();
    await door.$1.search(door.$2, _stop, enough: () => _allNear || !identical(door, _door));
  }

  /// Looks for the others on this network now: the user is waiting to see them.
  Future<void> look() async {
    final door = _door;
    if (door == null || _stop.stopped || _seekingNow) return;
    await _seek();
    if (_allNear || _seekingNow || _stop.stopped || !identical(door, _door)) return;
    if (DateTime.now().difference(_searched ?? DateTime(0)).abs() < const Duration(minutes: 1)) return;
    try {
      await _search(door);
    } on Stopped {
      // Closed.
    }
  }

  /// Whether a linked device answers at [a].
  Future<bool> reach(Address a) async => switch (_door) { (final n, final d) => await n.call(d, a), null => false };

  /// Leaves the devices here.
  void _part({bool soon = false}) {
    if (_door case (final n, final d)) n.leave(d);
    _door = null;
    for (final n in [..._nears.values]) {
      n.peer.onMessage = null;
      soon ? n.peer.closeSoon() : n.peer.close();
    }
    _nears.clear();
  }

  // ---------------------------------------------------------------- this one's

  /// How far this device's changes go, and the [_Count.run] they're counted in: another one when
  /// it's another file than before, or an older copy of it, so who reads it starts over too.
  /// One after another: an answer from before the last would look like an older copy.
  Future<_Count> _counted() => _oneCount.run(_countOnce);
  final _oneCount = Pool(1);

  Future<_Count> _countOnce() async {
    final (:device, :last) = await sync.place();
    final c = _count;
    final next = c == null || c.sync != device || last < c.last ? (sync: device, run: _newRun(), last: last) : (sync: device, run: c.run, last: last);
    if (next != c) {
      _count = next;
      _save();
    }
    return next;
  }

  /// Whether some of [names] is on none of the relays in use: they aren't those it was left on.
  bool _gone(Iterable<String> names) {
    final using = _room!.inUse.toSet();
    return using.isNotEmpty && names.any((n) => using.intersection(_keptBy[n] ?? const {}).isEmpty);
  }

  Future<void> _leaveOne(String name, Uint8List data, {bool notice = false}) =>
      _room!.leave(name, data, notice: notice, onKept: (_keptBy[name] = {}).add);

  Future<void> _leaveMine() async {
    final (sync: _, :run, :last) = await _stop.step(_counted());
    var m = _mine;
    if (m != null && (m.run != run || last < m.upTo)) m = null;
    final here = [for (final a in await _stop.step(_door?.$1.addresses() ?? Future.value(const <Address>[]))) addressText(a)].take(4).toList();
    var gone = false, fullGone = false;
    if (m != null) {
      fullGone = _gone(_names(_me, m.full));
      gone = fullGone || _gone(['is/$_me', if (m.tail case final t?) ..._names(_me, t)]);
      if (gone && !_room!.settled) {
        gone = fullGone = false;
        _leaveIn(times.again);
      }
    }
    if (m != null && !m.old && !gone && m.upTo == last && m.name == name && listEquals(m.addresses, here)) return;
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
    final next = _Mine(run: run, addresses: here, name: name, at: at, upTo: upTo, full: full!, tail: tail, lastTail: tail?.place ?? m?.lastTail ?? '');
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
  /// has. Throws [RelaysFailed] when neither a relay nor each of the others could be told: nothing
  /// changed then. Without relays they're told once they're near.
  Future<void> remove(String public) async {
    final to = [_me, ..._others.keys.where((k) => k != public)];
    final j = await _stop.step(_run(_movedFor, (_keys.device.secret, SyncKey.random().bytes, to)));
    try {
      await _stop.step(_room!.leave('moved/$_me', _bytes(j), notice: true));
    } on RelaysFailed {
      if (_room!.relays.isNotEmpty && !to.skip(1).every(_nears.containsKey)) rethrow;
    }
    await Future.wait([for (final n in _nears.values) n.peer.send({'moved': {'by': _me, 'is': j}})]);
    _moves[_me] = j;
    try {
      await _follow();
    } on Stopped {
      // On with the new key.
    }
  }

  /// Goes where the others went, if one of them removed a device.
  Future<void> _follow() => _following ??= _followOnce().whenComplete(() => _following = null);
  Future<void>? _following;

  /// What told of each key after [SyncKeys.old]'s, by the old one's [_keyId].
  final _moved = <String, Map>{};

  Future<void> _followOnce() async {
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
    final next = SyncKeys(SyncKey(shared), _keys.device, [_keys.shared, ..._keys.old].take(SyncKeys.mostOld).toList());
    await onKeys(next);
    _moved[_keyId(_keys.shared)] = {'by': by, 'is': j};
    _moved.removeWhere((id, _) => !next.old.map(_keyId).contains(id));
    _stop.check();
    _room!.close();
    _part(soon: true);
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
    if (j['count'] case {'sync': final String sync, 'run': final String run, 'last': final int last}) {
      _count = (sync: sync, run: run, last: last);
    } else if (j['mine'] case {'sync': final String sync} when _mine != null) {
      _count = (sync: sync, run: _mine!.run, last: _mine!.upTo);
    }
    if (j['moved'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        if (value is Map) _moved['$key'] = value;
      }
    }
    if (j['keptBy'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        if (value is List) _keptBy['$key'] = {...value.whereType<String>()};
      }
    }
    final all = j['carries'] == Sync.carries;
    if (j['others'] case final Map m) {
      for (final MapEntry(:key, :value) in m.entries) {
        if (value case {'name': final String name, 'at': final int at, 'run': final String run, 'upTo': final int upTo}) {
          _others['$key'] = _Other(name)
            ..at = at
            ..run = run
            ..upTo = all ? upTo : 0
            ..near = value['near'] is String ? value['near'] as String : ''
            ..said = _texts(value['said']);
        }
      }
    }
  }

  void _save() => file.schedule(() => {
        'me': _me,
        'carries': Sync.carries,
        'joined': _joined,
        'mine': ?_mine?.json,
        'keptBy': {for (final MapEntry(:key, :value) in _keptBy.entries) key: [...value]},
        'others': {
          for (final MapEntry(:key, :value) in _others.entries) key: {'name': value.name, 'at': value.at, 'run': value.run, 'upTo': value.upTo, 'near': value.near, 'said': value.said},
        },
        if (_count case final c?) 'count': {'sync': c.sync, 'run': c.run, 'last': c.last},
        if (_moved.isNotEmpty) 'moved': {..._moved},
      });

  /// Stops; the devices stay linked.
  void close() {
    if (_stop.stopped) return;
    _stop.stop();
    sync.shelf.db.onChange.remove(_changed);
    for (final t in [_next, _due, _latest, _refresh, _seeking, ..._met.values]) {
      t?.cancel();
    }
    _room?.close();
    _part();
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

  /// Where it was last met, and where it says it is.
  String near = '';
  List<String> said = const [];
}

/// A linked device that's here: how far its changes go, and how far it [got] this one's.
class _Near {
  _Near(this.peer);
  final NearPeer peer;
  String run = '';
  int upTo = 0, got = -1;
  Completer<({String run, int upTo, Uint8List bytes})?>? asked;
  Completer<void>? gone;
}

typedef _Count = ({String sync, String run, int last});

List<String> _texts(Object? j) => [if (j is List) ...j.whereType<String>().take(4)];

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
  const _Notice({required this.name, required this.at, required this.run, required this.upTo, required this.full, this.tail, this.addresses = const []});
  final String name, run;
  final List<String> addresses;
  final int at, upTo;
  final _Part full;
  final _Part? tail;

  static _Notice? of(Map j) {
    final full = _Part.of(j['full']), tail = _Part.of(j['tail']);
    if (full == null || (tail == null && j['tail'] != null)) return null;
    return switch (j) {
      {'name': final String name, 'at': final int at, 'run': final String run, 'upTo': final int upTo} =>
        _Notice(name: deviceName(name), at: at, run: run, upTo: upTo, full: full, tail: tail, addresses: _texts(j['addresses'])),
      _ => null,
    };
  }
}

/// What this device left last.
class _Mine {
  const _Mine({required this.addresses, required this.run, required this.name, required this.at, required this.upTo, required this.full, required this.tail, required this.lastTail});
  final String run, name, lastTail;
  final List<String> addresses;
  final int at, upTo;
  final _Part full;
  final _Part? tail;

  // A clock put back counts too.
  bool get old => DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)).abs() > SyncLink._keepFor;

  Map<String, Object> get notice => {'v': 1, 'name': name, 'at': at, 'run': run, 'upTo': upTo, 'full': full.json, 'tail': ?tail?.json, if (addresses.isNotEmpty) 'addresses': addresses};
  Map<String, Object> get json => {...notice, 'lastTail': lastTail};

  static _Mine? of(Object? j) {
    if (j case {'lastTail': final String lastTail}) {
      final n = _Notice.of(j);
      if (n != null) return _Mine(addresses: n.addresses, run: n.run, name: n.name, at: n.at, upTo: n.upTo, full: n.full, tail: n.tail, lastTail: lastTail);
    }
    return null;
  }
}

String _keyId(SyncKey k) => '${sha256.convert(k.bytes)}'.substring(0, 16);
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

Map<String, Object> _movedFor((Uint8List, Uint8List, List<String>) a) {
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
