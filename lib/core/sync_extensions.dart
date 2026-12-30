import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'sync.dart';
import 'work.dart';

/// The user's extensions and repos as sync carries them: which, from which repo and how they're set
/// up. Never their code, a sign-in, a password setting or what a site stored.
abstract interface class SyncedExtensions implements SyncedStore, Listenable {
  static const repos = 'repos', extensions = 'extensions';

  /// Reads the repos, and gives why, by name, for each that couldn't be.
  Future<Map<String, String>> readRepos();

  /// Follows [w] as far as this device does. Null once it did, or why it couldn't, in words for the
  /// user. [failed]: what [readRepos] gave.
  Future<String?> follow(Waiting w, Map<String, String> failed);

  bool has(String id);

  /// Whether uninstalling [id] would take a sign-in with it.
  bool signedIn(String id);
  String nameOf(String id);
}

typedef NotHere = ({String id, String name, String why});

/// Installs, sets up and uninstalls here what the user did on another device, one at a time, beside
/// everything else sync does: a repo can be slow or gone.
class ExtensionSync extends ChangeNotifier {
  ExtensionSync(this.sync, this.store);
  final Sync sync;
  final SyncedExtensions store;

  /// Being installed now, of how many.
  (int, int)? get installing => _installing;
  (int, int)? _installing;

  /// Those that couldn't be installed. A [run] tries them again when asked to, or once the other
  /// device changed them: changes keep coming in, and a repo that's gone shouldn't be asked each time.
  List<NotHere> notHere = const [];

  /// Those uninstalled on another device that the user is signed in to here ([answer]).
  List<({String id, String name})> asks = const [];
  var _asked = <String, Waiting>{};
  final _sure = <String>{};
  var _missed = <String, String>{};

  var _stop = Stop();
  Future<void>? _running;
  var _again = false, _retry = false;

  Future<void> run({bool retry = false}) {
    _retry |= retry;
    if (_running case final r?) {
      _again = true;
      return r;
    }
    final stop = _stop;
    return _running = _run(stop).whenComplete(() {
      if (stop.stopped) return;
      _running = null;
      if (_installing == null) return;
      _installing = null;
      notifyListeners();
    });
  }

  Future<void> _run(Stop stop) async {
    try {
      do {
        _again = false;
        await _once(stop);
      } while (_again);
    } on Stopped {
      // Not linked any more.
    } on StateError {
      // The database couldn't be read or written, which it says itself; the next run goes on.
    }
  }

  Future<void> _once(Stop stop) async {
    final retry = _retry;
    _retry = false;
    final all = await stop.step(sync.waiting(store));
    final wait = [for (final repo in const [true, false]) ...all.where((w) => (w.kind == SyncedExtensions.repos) == repo)];
    final before = {for (final x in notHere) x.id: x}, tried = <String, String>{};
    bool isNew(Waiting w) => w.kind == SyncedExtensions.extensions && w.value != null && !store.has(w.id) && (retry || _missed[w.id] != jsonEncode(w.value));
    final n = wait.where(isNew).length, missed = <NotHere>[], asked = <String, Waiting>{};
    if (wait.isEmpty && notHere.isEmpty && asks.isEmpty) return;
    Map<String, String>? failed;
    var done = 0;
    for (final w in wait) {
      if (w.kind == SyncedExtensions.extensions && w.value == null && store.has(w.id) && store.signedIn(w.id) && !_sure.contains(w.id)) {
        asked[w.id] = w;
        continue;
      }
      if (before[w.id] case final x? when w.value != null && !store.has(w.id) && !isNew(w)) {
        missed.add(x);
        tried[w.id] = _missed[w.id]!;
        continue;
      }
      final adds = isNew(w);
      if (adds) {
        _installing = (++done, n);
        notifyListeners();
        failed ??= await stop.step(store.readRepos());
      }
      final why = await stop.step(sync.followThing(store, w, () => store.follow(w, failed ?? const {})));
      if (why != null) {
        missed.add((id: w.id, name: switch (w.value) { {'name': final String name} => name, _ => w.id }, why: why));
        tried[w.id] = jsonEncode(w.value);
        continue;
      }
      _sure.remove(w.id);
    }
    _installing = null;
    notHere = missed;
    _missed = tried;
    _asked = asked;
    asks = [for (final id in asked.keys) (id: id, name: store.nameOf(id))];
    notifyListeners();
  }

  /// Uninstalls [id] here too, or keeps it, and then it comes back on the other devices.
  Future<void> answer(String id, {required bool uninstall}) async {
    final w = _asked[id];
    if (w == null) return;
    uninstall ? _sure.add(id) : await sync.keepThing(w);
    await run();
  }

  /// For screenshots of what the user sees.
  @visibleForTesting
  void show({(int, int)? installing, List<NotHere> notHere = const [], List<({String id, String name})> asks = const []}) {
    _installing = installing;
    this.notHere = notHere;
    this.asks = asks;
    notifyListeners();
  }

  /// Leaves what isn't done yet.
  void stop() {
    _stop.stop();
    _stop = Stop();
    _running = null;
    _installing = null;
    _again = false;
    notHere = const [];
    asks = const [];
    _asked = {};
    _sure.clear();
    _missed = {};
  }

  @override
  void dispose() {
    _stop.stop();
    super.dispose();
  }
}
