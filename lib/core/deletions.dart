import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'library.dart';
import 'models.dart';

/// Saved titles and chapters the user deletes: out of the library at once, off the disk when the
/// time to undo is over. One deletion waits at a time.
class Deletions {
  Deletions(this._library);
  final Library _library;

  /// Longer than the message that offers it is shown.
  static const undoFor = Duration(seconds: 8);

  Deletion? _waiting;
  final _running = <Deletion>{};

  /// [onDeleted] hears of each one whose files are gone, [onBack] of those in the library again:
  /// undone, or not deleted.
  Deletion start(Iterable<LibraryItem> items, {void Function(LibraryItem it)? onDeleted, void Function(List<LibraryItem> its)? onBack}) {
    unawaited(_waiting?.now());
    final d = Deletion._(this, [...items], onDeleted, onBack);
    _library.hide(d.items);
    _waiting = d;
    // What a changing folder holds is only known again once it's done.
    if (_library.writes.open) {
      d._timer = Awake.timer(undoFor, () => unawaited(d.now()));
    } else {
      unawaited(d.now());
    }
    return d;
  }

  bool get pending => _waiting != null || _running.isNotEmpty;

  /// Deletes what still waits. Null when nothing does.
  Future<void>? now() {
    unawaited(_waiting?.now());
    return _running.isEmpty ? null : Future.wait([for (final d in _running) d.done]);
  }

  /// Before [g] is written: its old files are gone, and they aren't deleted under the new ones.
  Future<void> settle(Gallery g) => _settle(g.key, g.seriesKey);

  /// The same before chapters are added to a series.
  Future<void> settleSeries(String key) => _settle(key, key);

  Future<void> _settle(String key, String series) async {
    bool same(Deletion d) => d.items.any((i) =>
        i.gallery.key == key || i.gallery.key == series || i.gallery.seriesKey == series && !_library.byKey.containsKey(series));
    if (_waiting case final d? when same(d)) unawaited(d.now());
    await Future.wait([for (final d in _running) if (same(d)) d.done]);
  }
}

class Deletion {
  Deletion._(this._of, this.items, this._onDeleted, this._onBack);
  final Deletions _of;
  final List<LibraryItem> items;
  final void Function(LibraryItem it)? _onDeleted;
  final void Function(List<LibraryItem> its)? _onBack;
  final _done = Completer<List<(LibraryItem, Object)>>();
  AwakeTimer? _timer;

  /// Those that couldn't be deleted, and why, once it's over.
  Future<List<(LibraryItem, Object)>> get done => _done.future;

  /// Whether they are back; not when their files are already being deleted.
  bool undo() {
    if (!_leave()) return false;
    _back(items);
    _done.complete(const []);
    return true;
  }

  /// Deletes without waiting any longer.
  Future<List<(LibraryItem, Object)>> now() {
    if (_leave()) unawaited(_delete());
    return done;
  }

  bool _leave() {
    if (_of._waiting != this) return false;
    _of._waiting = null;
    _timer?.cancel();
    return true;
  }

  void _back(List<LibraryItem> its) {
    _of._library.unhide(its);
    _onBack?.call(its);
  }

  Future<void> _delete() async {
    _of._running.add(this);
    final failed = <(LibraryItem, Object)>[];
    for (final it in items) {
      try {
        await _of._library.delete(it);
        _onDeleted?.call(it);
      } on Exception catch (e) {
        failed.add((it, e));
      }
    }
    if (failed.isNotEmpty) {
      _back([for (final (it, _) in failed) it]);
      unawaited(_of._library.scan(only: {for (final (it, _) in failed) it.path}));
    }
    _of._running.remove(this);
    _done.complete(failed);
  }
}
