import 'dart:async';
import 'dart:isolate';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;
import 'package:path/path.dart' as p;

import 'l10n.dart';
import 'local_works.dart';
import 'work.dart';

/// A drive that stopped answering.
class FolderSilent implements Exception {
  final String path;
  const FolderSilent(this.path);
  @override
  String toString() => tr("{folder} doesn't answer", {'folder': path});
}

/// Finds the titles in [root], several folders at once, and hands each folder's over as it's done:
/// a [Branch] with titles, or one that's the same as [was] (a folder's digest the last time) says.
/// The folders that couldn't be listed come with them. Ends at once with [stop].
Future<void> walkFolder(String root,
    {String? Function(String folder)? was, required Future<void> Function(Branch) onBranch, void Function(int files)? onFiles, required Stop stop, int readers = 4, Duration silence = const Duration(seconds: 60)}) async {
  final walk = _Walk(root, was ?? (_) => null, onBranch, onFiles, stop, silence);
  final pool = [for (var i = 0; i < readers; i++) _Reader()];
  final off = stop.onStop(() {
    for (final r in pool) {
      r.close();
    }
  });
  try {
    await walk.run(pool);
  } finally {
    off();
    for (final r in pool) {
      r.close();
    }
  }
}

/// A folder looked at piece by piece, until every folder in it was.
class _Node {
  _Node(this.path, this.parent, this.left);
  final String path;
  final _Node? parent;
  int left;
  bool others = false;
  final held = <Branch>[];
}

sealed class _Job {
  final String path;
  final _Node? parent;
  const _Job(this.path, this.parent);
}

class _Look extends _Job {
  const _Look(super.path, super.parent);
}

class _Around extends _Job {
  final _Node node;
  _Around(this.node) : super(node.path, node.parent);
}

class _Walk {
  _Walk(this.root, this.was, this.onBranch, this.onFiles, this.stop, this.silence);
  final String root;
  final String? Function(String) was;
  final Future<void> Function(Branch) onBranch;
  final void Function(int files)? onFiles;
  final Stop stop;
  final Duration silence;

  // The last first: a folder's own are finished before the next one's are begun, so few wait.
  final _jobs = <_Job>[];
  var _files = 0;

  Future<void> run(List<_Reader> readers) async {
    _jobs.add(_Look(root, null));
    var free = [...readers], failed = false;
    final busy = <Future<void>>{};
    while (_jobs.isNotEmpty || busy.isNotEmpty) {
      while (_jobs.isNotEmpty && free.isNotEmpty) {
        final job = _jobs.removeLast(), reader = free.removeLast();
        late final Future<void> run;
        run = _do(job, reader).whenComplete(() {
          busy.remove(run);
          free.add(reader);
        });
        busy.add(run);
      }
      try {
        await Future.any(busy);
      } on Object {
        failed = true;
        rethrow;
      } finally {
        if (failed || stop.stopped) {
          for (final b in busy) {
            b.ignore();
          }
        }
      }
      stop.check();
    }
  }

  Future<void> _do(_Job job, _Reader reader) async {
    final before = _files;
    void count(int n) {
      if (before + n > _files) onFiles?.call(_files = before + n);
    }

    final b = await stop.step(reader.ask(
        (switch (job) { _Look() => null, _Around(:final node) => (held: node.held, others: node.others) }, job.path, job.parent == null, was(job.path)), silence, count));
    if (b.folders.isNotEmpty) {
      final node = _Node(b.path, job.parent, b.folders.length);
      _jobs.addAll([for (final f in b.folders.reversed) _Look(f, node)]);
      return;
    }
    final parent = job.parent;
    if (parent != null) {
      if (b.held) {
        parent.held.add(b);
      } else if (b.works.isNotEmpty || b.same || b.unread.isNotEmpty || job is _Around) {
        parent.others = true;
      }
      if (--parent.left == 0) _jobs.add(_Around(parent));
    }
    if (!b.held) await stop.step(onBranch(b));
  }
}

typedef _Ask = (({List<Branch> held, bool others})?, String, bool, String?);

/// An isolate that answers one [_Ask] at a time.
class _Reader {
  Isolate? _isolate;
  SendPort? _to;
  ReceivePort? _from;
  Completer<Branch>? _answer;
  void Function()? _heard;
  void Function(int)? _count;
  bool _closed = false;

  final _ready = Completer<SendPort>();

  Future<void> _start() async {
    final from = _from = ReceivePort();
    from.listen((m) {
      _heard?.call();
      switch (m) {
        case final SendPort to:
          _ready.complete(to);
        case final int files:
          _count?.call(files);
        case final Branch b:
          _done((a) => a.complete(b));
        case [final Object e, final Object? at]:
          _done((a) => a.completeError(Exception('$e'), StackTrace.fromString('$at')));
      }
    });
    _isolate = await Isolate.spawn(_serve, (to: from.sendPort, language: language), onError: from.sendPort, debugName: 'folder reader');
    // Closed before it was there to be killed.
    if (_closed) _kill();
    _to = await _ready.future;
  }

  void _done(void Function(Completer<Branch>) f) {
    final a = _answer;
    _answer = null;
    if (a != null && !a.isCompleted) f(a);
  }

  /// Fails with [FolderSilent] once nothing was heard of it for [silence].
  Future<Branch> ask(_Ask q, Duration silence, void Function(int) count) async {
    if (_to == null) await _start();
    if (_closed) throw const Stopped();
    final answer = _answer = Completer<Branch>();
    _count = count;
    AwakeTimer? limit;
    _heard = () {
      limit?.cancel();
      limit = Awake.timer(silence, () => _done((a) => a.completeError(FolderSilent(q.$2))));
    };
    _heard!();
    _to!.send(q);
    try {
      return await answer.future;
    } finally {
      limit?.cancel();
      _heard = null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _kill();
    if (!_ready.isCompleted) {
      _ready.future.ignore();
      _ready.completeError(const Stopped());
    }
    _done((a) => a.completeError(const Stopped()));
  }

  void _kill() {
    // At its next file; one the drive never gives keeps only its own thread.
    _isolate?.kill(priority: Isolate.immediate);
    _from?.close();
  }
}

void _serve(({SendPort to, String language}) x) {
  setLanguage(x.language);
  final from = ReceivePort();
  x.to.send(from.sendPort);
  from.listen((m) {
    final (around, path, top, was) = m as _Ask;
    final since = Stopwatch()..start();
    void heard(int n) {
      if (since.elapsedMilliseconds < 200) return;
      since.reset();
      x.to.send(n);
    }

    x.to.send(around == null
        ? lookAt(p.normalize(path), top: top, was: was, onFiles: heard)
        : lookAround(p.normalize(path), around.held, others: around.others, was: was, onFiles: heard));
  });
}
