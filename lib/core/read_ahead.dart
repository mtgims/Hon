import 'dart:async';

import 'package:extension_engine/extension_engine.dart' show Awake, AwakeTimer;

import 'chapter_lists.dart';
import 'deletions.dart';
import 'downloads.dart';
import 'history.dart';
import 'library.dart';
import 'models.dart';
import 'reading_mode.dart';
import 'reading_on.dart';
import 'settings.dart';
import 'shelf.dart';
import 'store.dart';

/// Keeps the next chapters of the library's titles saved while they're read (`dl.ahead`), and
/// deletes those it fetched once they're read (`dl.aheadDelete`). A chapter the user asks for, or
/// deletes, is theirs from then on.
class ReadAhead {
  ReadAhead(this._settings, this._shelf, this._library, this._history, this._chapters, this._readingOn, this._downloads, this.file);
  final Settings _settings;
  final Shelf _shelf;
  final Library _library;
  final History _history;
  final ChapterLists _chapters;
  final ReadingOn _readingOn;
  final Downloads _downloads;
  final JsonFile file;

  /// Chapters queued here once, by series: true while they're to be deleted once read. Never queued
  /// here again, so one the user cancelled or deleted stays so.
  final _queued = <String, Map<String, bool>>{};

  static Map<String, Map<String, bool>> _parse(Object? j) => j is Map
      ? {for (final e in j.entries) e.key as String: (e.value as Map).cast<String, bool>()}
      : throw const FormatException('Not an object');

  Future<void> load() async => _queued.addAll(await file.readAs(_parse) ?? const {});

  void _save() => file.schedule(() => _queued);

  int get _wanted => int.tryParse(_settings.s('dl.ahead')) ?? 0;
  bool get _on => _wanted > 0 && !_settings.private && _settings.b('priv.history') && _library.away == null;

  bool _onFor(String series) => _on && _shelf.entries.containsKey(series) && _settings.downloadsFor(series) != 'never';

  /// A look this long into a chapter is reading it, as is a quarter of its pages.
  Duration lookFor = Duration(seconds: 30);

  String? _reading;
  int _from = 0;
  AwakeTimer? _look;

  /// The reader is at [page] of [chapter].
  void at(Gallery chapter, int page) {
    if (chapter.chapter.isEmpty || !_onFor(chapter.seriesKey)) return _stop();
    if (_reading != chapter.key) {
      _stop();
      _reading = chapter.key;
      _from = page;
      _look = Awake.timer(lookFor, () => _go(chapter));
    } else if (_look != null && page != _from && (page + 1) * 4 >= chapter.pages) {
      _go(chapter);
    }
  }

  void _stop() {
    _look?.cancel();
    _look = _reading = null;
  }

  void _go(Gallery chapter) {
    _look?.cancel();
    _look = null;
    unawaited(fetch(chapter).then((_) {}, onError: (Object _) {}));
  }

  /// Queues those of the next chapters after [chapter] that aren't saved.
  Future<void> fetch(Gallery chapter) async {
    final next = await _readingOn.after(chapter), key = chapter.seriesKey;
    await _history.loadSeries(key);
    // The settings, the library and the folder may have changed while its site was asked.
    if (!_onFor(key)) return;
    final had = _queued[key] ?? const {};
    for (final e in next.where((e) => !_chapters.finished(e)).take(_wanted)) {
      if (e.item != null || had.containsKey(e.gallery.key) || !_downloads.add(e.gallery, auto: true)) continue;
      (_queued[key] ??= {})[e.gallery.key] = true;
      _save();
    }
  }

  /// [key], a chapter or a series, is the user's: asked for or deleted by them.
  void leave(String key) {
    var changed = false;
    for (final MapEntry(key: series, value: chapters) in _queued.entries) {
      for (final c in [for (final MapEntry(:key, :value) in chapters.entries) if (value) key]) {
        if (c != key && series != key) continue;
        chapters[c] = false;
        changed = true;
      }
    }
    if (changed) _save();
  }

  /// The reader of [series] closed: its chapters fetched here and read since go, unless undone.
  Deletion? closed(String series) {
    _stop();
    final queued = _queued[series];
    if (queued == null || !_on || !_settings.b('dl.aheadDelete')) return null;
    final read = [
      for (final MapEntry(:key, value: mine) in queued.entries)
        if (mine)
          if (_library.byKey[key] case final it? when !it.linked && _history.finished(it.gallery)) it,
    ];
    if (read.isEmpty) return null;
    return _library.deletions.start(read, onDeleted: (it) {
      queued.remove(it.gallery.key);
      if (queued.isEmpty) _queued.remove(series);
      _save();
    }, onBack: (its) {
      for (final it in its) {
        leave(it.gallery.key);
      }
    });
  }
}
