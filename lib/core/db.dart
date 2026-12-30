import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'l10n.dart';
import 'store.dart';
import 'telemetry.dart';

/// One statement of a write.
typedef Op = (String sql, List<Object?> args);

/// The tables of a database file: [create] makes [version] in an empty file, [upgrade] takes an
/// older file up one version per entry (its key is the version it starts from).
class Schema {
  final int version;
  final List<String> create;
  final Map<int, List<String>> upgrade;
  const Schema(this.version, this.create, {this.upgrade = const {}});
}

/// Thrown by [Db.read] when SQLite finds the file damaged.
class DbDamaged implements Exception {
  final String message;
  const DbDamaged(this.message);
  @override
  String toString() => message;
}

/// A SQLite file on an isolate of its own (or in memory on this one, for tests), kept the way
/// [JsonFile] keeps a file:
/// - Writes come from writers ([addWriter]) as what changed since they were last asked, and go
///   in one transaction. A batch that fails stays, in order, ahead of newer ones; [error] says why
///   and it's tried again after [retryAfter].
/// - A damaged file is moved to `<name>.damaged-<time>` with its `-wal`, and replaced by the
///   last `.bak` that opens, or started empty. [recovered] tells.
/// - A file that can't be opened, or was made by a newer Hon, is never written in this run:
///   [unreadable] says why.
/// - `.bak` is made with `VACUUM INTO` a minute after start, when the last is a day old.
class Db extends ChangeNotifier implements Saved {
  final String path;
  final Schema schema;
  final List<Duration> retryAfter;
  final _Link _link;

  Db._(this.path, this.schema, this._link, {this.retryAfter = _retries});

  static const _retries = [Duration(seconds: 5), Duration(seconds: 30), Duration(minutes: 2), Duration(minutes: 5)];

  /// In memory, on this isolate: for tests and runs that keep nothing. Answers asynchronously,
  /// as the real one does.
  factory Db.memory(Schema schema, {List<Duration> retryAfter = _retries}) {
    final host = _Host()..open(':memory:', schema);
    return Db._(':memory:', schema, _Here(host), retryAfter: retryAfter);
  }

  /// [path] on its own isolate. A damaged file is replaced before this returns.
  static Future<Db> open(String path, Schema schema, {List<Duration> retryAfter = _retries}) async {
    await File(path).parent.create(recursive: true);
    final link = await _Away.start();
    final db = Db._(path, schema, link, retryAfter: retryAfter);
    final r = await link.call(_Open(path, schema)) as _Opened;
    db._opened(r);
    if (r.unreadable == null && !r.newer) db._backupTimer = Timer(const Duration(minutes: 1), () => unawaited(db._backup()));
    return db;
  }

  void _opened(_Opened r) {
    unreadable = r.newer
        ? tr('it was saved by a newer version of Hon')
        : r.unreadable == null
            ? null
            : describeSqlite(r.code, r.unreadable!, reading: true);
    if (r.recovered != null) recovered = r.recovered;
    notifyListeners();
  }

  @override
  String? error;
  @override
  String? unreadable;
  @override
  Recovery? recovered;
  DateTime? savedAt;

  @override
  void dismissRecovery() {
    recovered = null;
    notifyListeners();
  }

  /// Runs [f] where the database is, with [arg]. [f] must be a top-level or static function;
  /// [arg] and what it returns are copied between isolates.
  Future<R> read<A, R>(R Function(Database db, A arg) f, A arg) async {
    final r = await _link.call(_Read(f, arg));
    if (r is _Failed) throw r.damaged ? DbDamaged(r.message) : StateError(r.message);
    return r as R;
  }

  /// Runs [f] where the database is, in one write transaction after everything waiting to be
  /// written: what it reads is what's there, and what it writes goes in with it or not at all.
  /// A failure sets [error], like a write that fails, and throws.
  Future<R> change<A, R>(R Function(Database db, A arg) f, A arg) {
    _tell();
    unawaited(flush().then((_) {}, onError: (Object _) {}));
    if (unreadable != null) return Future.error(StateError(unreadable!));
    // After the writes in flight; writes don't wait for it, they don't depend on what it read.
    final run = _inOrder(() {
      final before = _writing;
      final run = (before ?? Future<void>.value()).then((_) => _link.call(_Change(f, arg))).then((r) => r, onError: (Object e) => _Failed('$e'));
      final done = run.then((_) {});
      _changes.add(done);
      done.then((_) => _changes.remove(done));
      return run;
    });
    return run.then((r) {
      if (r is _Failed) {
        error = r.described;
        notifyListeners();
        throw r.damaged ? DbDamaged(r.message) : StateError(r.message);
      }
      return r as R;
    });
  }

  /// Sets the damaged file aside and opens the last `.bak`, or an empty one: for a damage found
  /// after opening, by a read.
  Future<void> recover() async => _opened(await _link.call(_Recover(path, schema)) as _Opened);

  /// Told whenever something is to be written, before it is.
  final onChange = <void Function()>[];

  void _tell() {
    for (final f in [...onChange]) {
      f();
    }
  }

  final _writers = <List<Op> Function()>[];

  /// [delta] gives what changed since it was last asked; it's asked at each write.
  void addWriter(List<Op> Function() delta) => _writers.add(delta);

  final _queue = <List<Op>>[];
  Timer? _timer;
  Duration _after = Duration.zero;
  // The write in flight: done with its failure, never failing, so it can be chained in any zone.
  Future<AsyncError?>? _writing;
  final _changes = <Future<void>>{};

  // The order of writes and changes is the database's own, kept where its isolate answers (the
  // root zone), not in the zone of whoever asked: a write asked for from a zone that runs only
  // now and then (a test's fake clock) would hold up every write after it.
  T _inOrder<T>(T Function() f) => _link is _Here ? f() : Zone.root.run(f);

  /// Writes [after] this, or sooner if one is due sooner. Leaving the app writes at once.
  void schedule({Duration after = const Duration(milliseconds: 400)}) {
    _tell();
    // In memory nothing is kept anyway: changes go in when something reads.
    if (_link is _Here) return;
    if (_timer != null && after >= _after) return;
    _timer?.cancel();
    _after = after;
    _timer = Timer(after, () => unawaited(flush().then((_) {}, onError: (Object _) {})));
  }

  /// Writes [ops] now, ahead of nothing that's waiting.
  Future<void> writeNow(List<Op> ops) {
    _tell();
    _queue.add(ops);
    return flush();
  }

  @override
  bool get unsaved => _queue.isNotEmpty && (error != null || unreadable != null);

  @override
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    for (final w in _writers) {
      final ops = w();
      if (ops.isNotEmpty) _queue.add(ops);
    }
    if (_queue.isEmpty || unreadable != null) return _writing == null ? Future.value() : _thrown(_writing!);
    // Only a write in flight is kept: a finished future made in another zone (the app made in a
    // test's runAsync) would run what's chained to it in that zone, never under the fake clock.
    final done = _inOrder(() {
      final before = _writing;
      final done = (before ?? Future<void>.value()).then((_) => _write()).then<AsyncError?>((_) => null, onError: (Object e, StackTrace s) => AsyncError(e, s));
      _writing = done;
      done.then((_) {
        if (identical(_writing, done)) _writing = null;
      });
      return done;
    });
    return _thrown(done);
  }

  // Failures travel as values between zones, which errors can't cross, and are thrown here, in
  // the caller's.
  static Future<void> _thrown(Future<AsyncError?> f) => f.then((e) {
        if (e != null) Error.throwWithStackTrace(e.error, e.stackTrace);
      });

  @override
  Future<void> retry() {
    _retry?.cancel();
    _retry = null;
    return flush();
  }

  Timer? _retry;
  int _failures = 0;

  Future<void> _write() async {
    if (_queue.isEmpty) return;
    final batches = [..._queue];
    final r = await Telemetry.span('db.write', () => _link.call(_Write(batches)), {'ops': batches.fold<int>(0, (n, b) => n + b.length)});
    if (r is _Failed) {
      error = r.described;
      _retry?.cancel();
      _retry = Timer(retryAfter[_failures.clamp(0, retryAfter.length - 1)], () => unawaited(flush().then((_) {}, onError: (Object _) {})));
      _failures++;
      notifyListeners();
      throw StateError(r.message);
    }
    _queue.removeRange(0, batches.length);
    _retry?.cancel();
    _retry = null;
    _failures = 0;
    savedAt = DateTime.now();
    if (error != null) {
      error = null;
      notifyListeners();
    }
  }

  Timer? _backupTimer;

  Future<void> _backup() async {
    final bak = File('$path.bak');
    if (await bak.exists() && DateTime.now().difference(await bak.lastModified()) < const Duration(days: 1)) return;
    await backupNow();
  }

  /// `.bak` now, whatever its age, with everything done so far: before a change that touches
  /// much of the file. Throws when it can't be made, and the last one stays.
  Future<void> backupNow() async {
    if (_link is _Here) return;
    // What can't be read is no copy to keep over one that can.
    if (unreadable != null) throw StateError(unreadable!);
    await flush();
    final r = await Telemetry.span('db.backup', () => _link.call(_Backup('$path.bak')));
    if (r is _Failed) throw StateError(r.message);
  }

  @override
  @visibleForTesting
  void show({String? error, String? unreadable, Recovery? recovered}) {
    this.error = error;
    this.unreadable = unreadable;
    this.recovered = recovered;
    notifyListeners();
  }

  /// Writes what waits, then closes the file.
  Future<void> close() => _closing ??= _close();
  Future<void>? _closing;

  Future<void> _close() async {
    _backupTimer?.cancel();
    try {
      await flush();
      await Future.wait([..._changes]);
    } finally {
      _retry?.cancel();
      _timer?.cancel();
      await _link.close();
    }
  }

  @override
  void dispose() {
    _backupTimer?.cancel();
    _timer?.cancel();
    _retry?.cancel();
    super.dispose();
  }
}

// ---------------------------------------------------------------- the side the database is on

sealed class _Msg {}

class _Open extends _Msg {
  final String path;
  final Schema schema;
  _Open(this.path, this.schema);
}

class _Recover extends _Open {
  _Recover(super.path, super.schema);
}

class _Read extends _Msg {
  final Function f;
  final Object? arg;
  _Read(this.f, this.arg);
}

class _Change extends _Read {
  _Change(super.f, super.arg);
}

class _Write extends _Msg {
  final List<List<Op>> batches;
  _Write(this.batches);
}

class _Backup extends _Msg {
  final String to;
  _Backup(this.to);
}

class _Close extends _Msg {}

class _Opened {
  final String? unreadable;
  final int? code;
  final bool newer;
  final Recovery? recovered;
  const _Opened({this.unreadable, this.code, this.newer = false, this.recovered});
}

class _Failed {
  final String message;
  final bool damaged;
  final int? code;
  const _Failed(this.message, {this.damaged = false, this.code});

  String get described => describeSqlite(code, message);
}

/// Why SQLite couldn't do it, as a user would say it: [JsonFile]'s words where they're the same.
String describeSqlite(int? code, String message, {bool reading = false}) => switch (code) {
      // SQLITE_PERM, SQLITE_READONLY, SQLITE_CANTOPEN
      3 || 8 || 14 => reading ? tr("Hon isn't allowed to read it") : tr("Hon isn't allowed to write there"),
      // SQLITE_FULL
      13 => tr('the disk is full'),
      // SQLITE_BUSY, SQLITE_LOCKED
      5 || 6 => tr('another program is using it'),
      _ => message,
    };

// SQLITE_CORRUPT, SQLITE_NOTADB
bool _isDamage(SqliteException e) => e.resultCode == 11 || e.resultCode == 26;

class _Host {
  Database? db;
  final _statements = <String, PreparedStatement>{};

  Object? handle(_Msg m) {
    try {
      return switch (m) {
        _Recover(:final path, :final schema) => _recover(path, schema),
        _Open(:final path, :final schema) => open(path, schema),
        _Change(:final f, :final arg) => _change(f, arg),
        _Read(:final f, :final arg) => db == null ? const _Failed('not open') : f(db!, arg),
        _Write(:final batches) => _write(batches),
        _Backup(:final to) => _backup(to),
        _Close() => _close(),
      };
    } on SqliteException catch (e) {
      return _Failed(e.message, damaged: _isDamage(e), code: e.resultCode);
    } catch (e) {
      return _Failed('$e');
    }
  }

  _Opened open(String path, Schema schema) {
    if (path == ':memory:') {
      db = sqlite3.openInMemory();
      _make(db!, schema, 0);
      return const _Opened();
    }
    final existed = File(path).existsSync();
    Database? d;
    try {
      d = sqlite3.open(path);
      final v = d.select('PRAGMA user_version').first.values.first as int;
      // Reading the schema is what fails on a file that isn't a database.
      d.select('SELECT count(*) FROM sqlite_master');
      if (v > schema.version) {
        d.close();
        db = sqlite3.open(path, mode: OpenMode.readOnly);
        return const _Opened(newer: true);
      }
      d
        ..execute('PRAGMA journal_mode = WAL')
        ..execute('PRAGMA synchronous = NORMAL');
      _make(d, schema, v);
      db = d;
      return const _Opened();
    } on SqliteException catch (e) {
      d?.close();
      if (existed && _isDamage(e)) return _recover(path, schema);
      return _Opened(unreadable: e.message, code: e.resultCode);
    }
  }

  void _make(Database d, Schema schema, int from) {
    if (from == schema.version) return;
    d.execute('BEGIN IMMEDIATE');
    try {
      if (from == 0) {
        schema.create.forEach(d.execute);
      } else {
        for (var v = from; v < schema.version; v++) {
          (schema.upgrade[v] ?? const []).forEach(d.execute);
        }
      }
      d.execute('PRAGMA user_version = ${schema.version}');
      d.execute('COMMIT');
    } catch (_) {
      d.execute('ROLLBACK');
      rethrow;
    }
  }

  _Opened _recover(String path, Schema schema) {
    _close();
    final keptAs = '$path.damaged-${_stamp(DateTime.now())}';
    for (final end in ['', '-wal', '-shm']) {
      final f = File('$path$end');
      if (f.existsSync()) f.renameSync('$keptAs$end');
    }
    final bak = File('$path.bak');
    if (bak.existsSync()) {
      final from = bak.lastModifiedSync();
      bak.copySync(path);
      final r = open(path, schema);
      if (r.unreadable == null && !r.newer && db != null) return _Opened(recovered: (copyFrom: from, keptAs: keptAs));
      _close();
      for (final end in ['', '-wal', '-shm']) {
        final f = File('$path$end');
        if (f.existsSync()) f.deleteSync();
      }
    }
    final r = open(path, schema);
    return r.unreadable != null || r.newer ? r : _Opened(recovered: (copyFrom: null, keptAs: keptAs));
  }

  Object? _write(List<List<Op>> batches) {
    final d = db;
    if (d == null) return const _Failed('not open');
    d.execute('BEGIN IMMEDIATE');
    try {
      for (final ops in batches) {
        for (final (sql, args) in ops) {
          (_statements[sql] ??= d.prepare(sql, persistent: true)).execute(args);
        }
      }
      d.execute('COMMIT');
    } catch (_) {
      if (!d.autocommit) d.execute('ROLLBACK');
      rethrow;
    }
    return null;
  }

  Object? _change(Function f, Object? arg) {
    final d = db;
    if (d == null) return const _Failed('not open');
    d.execute('BEGIN IMMEDIATE');
    try {
      final r = f(d, arg);
      d.execute('COMMIT');
      return r;
    } catch (_) {
      if (!d.autocommit) d.execute('ROLLBACK');
      rethrow;
    }
  }

  Object? _backup(String to) {
    final d = db;
    if (d == null) return const _Failed('not open');
    final tmp = File('$to.tmp');
    if (tmp.existsSync()) tmp.deleteSync();
    d.execute('VACUUM INTO ?', [tmp.path]);
    // Renamed before it's on the disk, a power cut would leave an empty copy in the old one's place.
    final f = tmp.openSync(mode: FileMode.append);
    try {
      f.flushSync();
    } finally {
      f.closeSync();
    }
    tmp.renameSync(to);
    return null;
  }

  Object? _close() {
    for (final s in _statements.values) {
      s.close();
    }
    _statements.clear();
    db?.close();
    db = null;
    return null;
  }
}

String _stamp(DateTime t) {
  String two(int n) => '$n'.padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

abstract class _Link {
  Future<Object?> call(_Msg m);
  Future<void> close();
}

class _Here implements _Link {
  final _Host host;
  _Here(this.host);
  @override
  Future<Object?> call(_Msg m) => Future.microtask(() => host.handle(m));
  @override
  Future<void> close() async => host.handle(_Close());
}

class _Away implements _Link {
  final SendPort _to;
  final Isolate _isolate;
  final _replies = ReceivePort();
  final _waiting = <int, Completer<Object?>>{};
  int _next = 0;

  _Away._(this._to, this._isolate) {
    _replies.listen((m) {
      final (int id, Object? r) = m as (int, Object?);
      _waiting.remove(id)?.complete(r);
    });
  }

  static Future<_Away> start() async {
    final ready = ReceivePort();
    final errors = ReceivePort();
    final iso = await Isolate.spawn(_main, ready.sendPort, onError: errors.sendPort, debugName: 'db');
    final to = await ready.first as SendPort;
    final a = _Away._(to, iso);
    // A database isolate that dies fails what waits on it, instead of leaving it hanging.
    errors.listen((e) {
      for (final c in a._waiting.values) {
        c.complete(_Failed('$e'));
      }
      a._waiting.clear();
    });
    return a;
  }

  static void _main(SendPort ready) {
    final host = _Host();
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    inbox.listen((m) {
      final (int id, _Msg msg, SendPort reply) = m as (int, _Msg, SendPort);
      reply.send((id, host.handle(msg)));
      if (msg is _Close) inbox.close();
    });
  }

  bool _closed = false;

  @override
  Future<Object?> call(_Msg m) {
    // The database's isolate is gone: nothing would answer.
    if (_closed) return Future.error(StateError('hon.db is closed'));
    final c = Completer<Object?>();
    final id = _next++;
    _waiting[id] = c;
    _to.send((id, m, _replies.sendPort));
    return c.future;
  }

  @override
  Future<void> close() async {
    await call(_Close());
    _closed = true;
    _replies.close();
    _isolate.kill();
  }
}
