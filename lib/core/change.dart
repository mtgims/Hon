import 'package:flutter/foundation.dart';

// Hon's one way for a store to say what changed, and for what's worked out from it (a
// Derived, a Watch in the UI) to depend on exactly that.

/// One part of a [Store]: a setting or a group of them, a series, a category. Listening to it
/// hears only that part's changes (and the store's changes to everything).
class Part implements Listenable {
  final Store store;
  final Object key;
  const Part(this.store, this.key);

  Object get version => store.versionOf(key);

  @override
  void addListener(VoidCallback f) => store._watcher(key).addListener(f);
  @override
  void removeListener(VoidCallback f) => store._watchers[key]?.removeListener(f);

  @override
  bool operator ==(Object other) => other is Part && identical(other.store, store) && other.key == key;
  @override
  int get hashCode => Object.hash(identityHashCode(store), key);
  @override
  String toString() => 'Part($key)';
}

class _Watcher extends ChangeNotifier {
  _Watcher(this._drop);
  final VoidCallback _drop;
  void tell() => notifyListeners();
  @override
  void removeListener(VoidCallback f) {
    super.removeListener(f);
    if (!hasListeners) _drop();
  }
}

mixin Store on ChangeNotifier {
  int _every = 0;
  final _versions = <Object, int>{};
  final _watchers = <Object, _Watcher>{};

  /// Moves on every notification, whatever changed.
  int generation = 0;

  Part part(Object key) => Part(this, key);

  /// Changes when [part] does, and when everything does.
  Object versionOf(Object part) => (_every, _versions[part] ?? 0);

  /// The versions as they are now, to compare with [versionOf] later.
  Object Function(Object part) versionsNow() {
    final every = _every, parts = Map.of(_versions);
    return (part) => (every, parts[part] ?? 0);
  }

  /// Whether a read of [key] is covered by listening to [part]. Stores with grouped parts (a
  /// prefix) say so here.
  bool covers(Object part, Object key) => part == key;

  _Watcher _watcher(Object key) => _watchers[key] ??= _Watcher(() => _watchers.remove(key));

  /// [parts] changed: their versions move, their listeners hear it, and so does everyone
  /// listening to the whole store unless [quiet].
  @protected
  void changed(Iterable<Object> parts, {bool quiet = false}) {
    for (final p in parts) {
      _versions.update(p, (v) => v + 1, ifAbsent: () => 1);
    }
    for (final p in parts) {
      _watchers[p]?.tell();
    }
    if (!quiet) notifyListeners();
  }

  /// Everything changed.
  @protected
  void changedAll() {
    _every++;
    _versions.clear();
    for (final w in [..._watchers.values]) {
      w.tell();
    }
    notifyListeners();
  }

  @override
  void notifyListeners() {
    generation++;
    super.notifyListeners();
  }

  /// Notes that [key] was read, for [Reads].
  @protected
  void read(Object key) => Reads._note(this, key);
}

/// What a piece of code read from stores, so a [Derived] or a Watch can check, in debug
/// builds, that it listens to everything it uses: listening to too little leaves a stale value.
class Reads {
  static final _open = <Reads>[];
  final _seen = <(Store, Object)>{};

  /// Told of every read, for tests that check what a whole page reads.
  @visibleForTesting
  static void Function(Store store, Object key)? spy;

  static void _note(Store store, Object key) {
    spy?.call(store, key);
    if (_open.isNotEmpty) _open.last._seen.add((store, key));
  }

  /// [f]'s value, with the reads it made in [reads].
  static (T, Set<(Store, Object)>) of<T>(T Function() f) {
    final r = Reads();
    _open.add(r);
    try {
      return (f(), r._seen);
    } finally {
      _open.removeLast();
    }
  }

  /// The reads in [seen] that none of [on] covers.
  static List<Object> missing(Set<(Store, Object)> seen, Iterable<Listenable> on) => [
        for (final (store, key) in seen)
          if (!on.any((l) => identical(l, store) || l is Part && identical(l.store, store) && store.covers(l.key, key))) key,
      ];
}

/// A value worked out from parts of stores, kept until one of them changes.
class Derived<T> {
  Derived(this._compute, {required this.on});
  final T Function() _compute;
  final List<Part> on;
  List<Object>? _stamp;
  late T _value;

  /// Counts, for whoever reads it, as reading its parts.
  T get value {
    for (final p in on) {
      Reads._note(p.store, p.key);
    }
    final stamp = [for (final p in on) p.version];
    if (_stamp case final s? when listEquals(s, stamp)) return _value;
    if (kDebugMode) {
      final (v, seen) = Reads.of(_compute);
      final left = Reads.missing(seen, on);
      assert(left.isEmpty, 'Derived reads $left but listens only to $on');
      _value = v;
    } else {
      _value = _compute();
    }
    _stamp = stamp;
    return _value;
  }
}
