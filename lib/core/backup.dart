import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'gunzip.dart';
import 'history.dart';
import 'hon_db.dart';
import 'chapter_filter.dart';
import 'l10n.dart';
import 'mihon_backup.dart' show mihonPrefix;
import 'models.dart';
import 'settings.dart';
import 'shelf.dart';
import 'summaries.dart';
import 'telemetry.dart';

/// An extension or site a backup has that couldn't be installed, and why.
typedef NotInstalled = ({String name, String why});

/// The user's extensions, as a backup keeps them: which, from which repo, and how they're set up.
/// Never a sign-in, a password setting or what a site stored.
abstract interface class BackedUpExtensions {
  Map<String, Object?> backup();

  /// Adds [j]'s repos and installs what isn't here from them; [progress] hears how many of how
  /// many are done. One already here takes [j]'s settings, or with [add] only those not set here.
  /// Nothing is uninstalled. Safe to run again.
  Future<List<NotInstalled>> restore(Map<String, dynamic> j, {required bool add, void Function(int done, int all)? progress});
}

const backupExtension = 'honbackup';

/// A backup is gzipped JSON:
/// ```
/// {"format": "hon-backup", "version": 1, "hon": "1.5.0", "at": "…Z",
///  "settings": …, "library": …, "history": …, "extensions": …}
/// ```
/// `settings` and `library` are what the exports of each hold, `history` is [historyJson]. What an
/// older Hon doesn't know in it is left alone; without a `history`, restoring leaves the one here; [_version] goes up only when it must not read it.
const _format = 'hon-backup', _version = 1;

/// The largest file read, and what it may unpack to.
const _maxBytes = 256 << 20, _maxUnpacked = 1 << 30;

/// What a backup holds, for showing before anything is changed.
class BackupLook {
  BackupLook._(this._file, this._keys, this._settings, this._extensions,
      {required this.at, required this.titles, required this.readings, required this.categories, required this.rules, required this.extensions, required this.repos});

  /// As it was when it was looked at: what's restored is what was shown.
  final Uint8List _file;
  final List<String> _keys;
  final Map<String, dynamic> _settings, _extensions;

  final DateTime at;
  final int titles, readings, categories, rules;

  /// Names, and addresses of repos.
  final List<String> extensions, repos;

  static const maxBytes = _maxBytes;
}

/// What was here before a backup was restored.
typedef BeforeRestore = ({String key, DateTime at, int titles});

/// Everything the user made in Hon as one file, and back. Restoring keeps what was there first
/// ([earlier]); the library and history go in with one transaction, so they're all in or not at all.
class Backups extends ChangeNotifier {
  Backups(this.shelf, this.history, this.summaries, this.settings, this.extensions, {this.dir, required this.version, this.clock = DateTime.now});
  final Shelf shelf;
  final History history;
  final Summaries summaries;
  final Settings settings;
  final BackedUpExtensions extensions;

  /// Where [earlier] ones are kept; null keeps them in memory.
  final Directory? dir;
  final String Function() version;
  final DateTime Function() clock;

  static const mostEarlier = 3;

  bool get busy => _busy;
  var _busy = false;

  /// Extensions installed so far, of how many, while a restore is at them.
  (int, int)? get installing => _installing;
  (int, int)? _installing;

  /// The file, with everything done so far.
  Future<Uint8List> make() => _make(settings.export());

  Future<Uint8List> _make(Map<String, dynamic> settings) async {
    await history.flush();
    return Telemetry.span('backup.make', () => shelf.db.read(_pack, (
          top: {'format': _format, 'version': _version, 'hon': version(), 'at': clock().toUtc().toIso8601String(), 'settings': settings, 'extensions': extensions.backup()},
          library: shelf.header,
        )));
  }

  /// Throws a [FormatException] that says why when [file] isn't a whole backup.
  static Future<BackupLook> look(Uint8List file) async {
    if (file.length > _maxBytes) throw FormatException(tr('The file is too large'));
    return Isolate.run(() => _look(file));
  }

  /// [l] joins what's here ([add]), or takes its place. Gives the extensions that couldn't be
  /// installed: [install] tries again.
  Future<List<NotInstalled>> restore(BackupLook l, {required bool add}) => _alone(() async {
        final titles = shelf.entries.length;
        await _keep(await _make(settings.snapshot()), titles);
        return _restore(l, add: add);
      });

  /// Keeps what's here now, to go back to like what was there before a restore.
  Future<void> keepNow() => _alone(() async => _keep(await _make(settings.snapshot()), shelf.entries.length));

  Future<List<NotInstalled>> install(BackupLook l, {required bool add}) => _alone(() => _install(l, add: add));

  Future<List<NotInstalled>> _restore(BackupLook l, {required bool add}) async {
    final moved = <String, ReadingMove>{};
    if (add) {
      for (final k in l._keys) {
        final at = shelf.whereNow(k), e = at == k ? null : shelf[at];
        if (e != null) moved[k] = (from: e.gallery, to: e.gallery, filter: settings.chapterFilterFor(at));
      }
    }
    await Telemetry.span('backup.restore', () => shelf.changeThere(_put, (file: l._file, add: add, moved: moved, readings: !add || settings.b('priv.history'))));
    settings.fromBackup(l._settings, add: add, folder: await _folderThere(l._settings['dl.dir']));
    await history.reload();
    await summaries.load();
    return _install(l, add: add);
  }

  static Future<bool> _folderThere(Object? path) async => path is String && p.isAbsolute(path) && await Directory(path).exists();

  Future<List<NotInstalled>> _install(BackupLook l, {required bool add}) async {
    try {
      return await extensions.restore(l._extensions, add: add, progress: (done, all) {
        _installing = (done, all);
        notifyListeners();
      });
    } finally {
      _installing = null;
    }
  }

  // ---------------------------------------------------------------- what was here before

  final _inMemory = <String, Uint8List>{};

  Future<void> _keep(Uint8List file, int titles, {String? not}) async {
    final key = '${'${clock().microsecondsSinceEpoch}'.padLeft(20, '0')}-$titles.$backupExtension';
    if (dir case final d?) {
      await d.create(recursive: true);
      await writeWhole(File(p.join(d.path, key)), file);
    } else {
      _inMemory[key] = file;
    }
    for (final e in (await earlier()).where((e) => e.key != not).skip(mostEarlier)) {
      await _drop(e.key);
    }
  }

  Future<void> _drop(String key) async {
    _inMemory.remove(key);
    if (dir case final d?) await File(p.join(d.path, key)).delete();
  }

  /// What restores replaced or added to, newest first.
  Future<List<BeforeRestore>> earlier() async {
    final names = [
      ..._inMemory.keys,
      if (dir case final d? when await d.exists()) await for (final f in d.list()) p.basename(f.path),
    ]..sort((a, b) => b.compareTo(a));
    final name = RegExp('^(\\d{20})-(\\d+)\\.$backupExtension\$');
    return [
      for (final n in names)
        if (name.firstMatch(n) case final m?) (key: n, at: DateTime.fromMicrosecondsSinceEpoch(int.parse(m[1]!)), titles: int.parse(m[2]!)),
    ];
  }

  /// The user cleared their history: it goes from what's kept here too.
  Future<void> forgetHistory() async {
    for (final e in await earlier()) {
      if (_inMemory[e.key] case final f?) {
        _inMemory[e.key] = _withoutHistory(f);
      } else {
        final f = File(p.join(dir!.path, e.key)), bytes = await f.readAsBytes();
        await writeWhole(f, await Isolate.run(() => _withoutHistory(bytes)));
      }
    }
  }

  /// What's here now is kept in the place of the one gone back to.
  Future<void> goBack(BeforeRestore to) => _alone(() async {
        final l = await look(_inMemory[to.key] ?? await File(p.join(dir!.path, to.key)).readAsBytes());
        await _keep(await _make(settings.snapshot()), shelf.entries.length, not: to.key);
        await _restore(l, add: false);
        await _drop(to.key);
      });

  Future<T> _alone<T>(Future<T> Function() f) async {
    if (_busy) throw StateError(tr('A backup is already being restored'));
    _busy = true;
    notifyListeners();
    try {
      return await f();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}

/// [bytes] as [f], which is the old one or the new one whole whatever happens meanwhile.
Future<void> writeWhole(File f, Uint8List bytes) async {
  final tmp = File('${f.path}.tmp');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
  } on FileSystemException {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

Map<String, dynamic> _read(Uint8List file) {
  if (file.length < 2 || file[0] != 0x1f || file[1] != 0x8b) throw FormatException(tr("It isn't a Hon backup"));
  final bytes = gunzip(file, _maxUnpacked);
  if (bytes == null) throw FormatException(tr('The backup is damaged or incomplete'));
  final Object? j;
  try {
    j = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    throw FormatException(tr("It isn't a Hon backup"));
  }
  if (j is! Map<String, dynamic> || j['format'] != _format || j['version'] is! int) throw FormatException(tr("It isn't a Hon backup"));
  if (j['version'] as int > _version) throw FormatException(tr('It was made by a newer version of Hon'));
  return j;
}

Uint8List _withoutHistory(Uint8List file) => gzip.encode(JsonUtf8Encoder().convert(_read(file)..remove('history'))) as Uint8List;

BackupLook _look(Uint8List file) {
  final j = _read(file);
  try {
    final library = j['library'] as Map, history = j['history'] as List? ?? const [];
    final settings = j['settings'] as Map<String, dynamic>, extensions = j['extensions'] as Map<String, dynamic>;
    return BackupLook._(
      file,
      [for (final e in library['entries'] as List) ?ShelfEntry.fromJson(e)?.key, for (final s in history) (s as Map)['key'] as String].where((k) => k.startsWith(mihonPrefix)).toSet().toList(),
      settings,
      extensions,
      at: DateTime.parse(j['at'] as String).toLocal(),
      titles: Shelf.titlesIn(library),
      readings: readingsIn(history),
      categories: (library['categories'] as List).length,
      rules: (settings['rules'] as List? ?? const []).length,
      extensions: [for (final x in extensions['installed'] as List) (x as Map)['name'] as String],
      repos: [for (final x in extensions['repos'] as List) (x as Map)['url'] as String],
    );
  } on TypeError {
    throw FormatException(tr('The backup is damaged or incomplete'));
  } on FormatException {
    throw FormatException(tr('The backup is damaged or incomplete'));
  }
}

// ---------------------------------------------------------------- run where the database is

Uint8List _pack(Database db, ({Map<String, Object?> top, Map<String, dynamic> library}) a) =>
    gzip.encode(JsonUtf8Encoder().convert({...a.top, 'library': libraryJson(db, a.library), 'history': historyJson(db)})) as Uint8List;

void _put(Database db, (Map<String, dynamic>, ({Uint8List file, bool add, Map<String, ReadingMove> moved, bool readings})) a) {
  final (head, job) = a;
  final j = _read(job.file);
  putLibrary(db, j['library'] as Map, head: head, add: job.add, now: {for (final m in job.moved.entries) m.key: m.value.to.seriesKey});
  final history = j['history'] as List?;
  if (!job.readings || history == null) return;
  putHistory(db, history, add: job.add);
  if (job.moved.isEmpty) return;
  final entries = {for (final e in (j['library'] as Map)['entries'] as List) if (ShelfEntry.fromJson(e) case final x?) x.key: x.gallery};
  copyReadingsIn(db, [
    for (final MapEntry(:key, value: m) in job.moved.entries)
      if (entries[key] case final from?) (from: from, to: Gallery.fromJson(m.to.toJson())..chapters = readChapters(db, m.to.seriesKey), filter: m.filter),
  ]);
}
