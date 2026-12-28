import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import 'gunzip.dart';
import 'history.dart';
import 'hon_db.dart';
import 'l10n.dart';
import 'list_edit.dart';
import 'models.dart';
import 'shelf.dart';
import 'telemetry.dart';
import 'work.dart';

part 'sync_things.dart';

/// Another device's changes were made at a time that hasn't come yet: its clock, or this one's, is
/// wrong, and "the latest wins" would go by it.
class WrongClock implements Exception {
  @override
  String toString() => tr('The clock of one of the devices is wrong');
}

/// What taking another device's changes did. With [refused], nothing: it would have taken away
/// [removes], which the user is asked about first.
typedef Taken = ({int added, Removes removes, int readings, bool refused, bool cleared, Set<String> series, Set<String> titles});

/// Keeps the library and what was read the same on the user's devices. While it's on, hon.db notes
/// when each title, category and reading last changed and on which device, by triggers, so no write
/// can miss it; until then there's no such record. Two devices that took each other's [changes], in
/// any order and as often as they like, have the same.
///
/// The latest change wins, apart for each of: a title being in the library, its categories, a
/// category, where a chapter was left, whether it's read, and whether History lists it.
///
/// What the user has in other files ([stores]) is compared with what was last noted of it instead,
/// before anything is said to another device and when a device's changes came in.
class Sync {
  Sync(this.shelf, this.history, [this.stores = const []]);
  final Shelf shelf;
  final History history;
  final List<SyncedStore> stores;

  Future<bool> get on async => await shelf.db.read(_device, null) != null;

  /// Starts noting changes, with everything there is as the first; goes on if it was on.
  Future<void> start() async {
    await history.settled();
    await shelf.db.flush();
    await shelf.db.change(_start, _newDevice());
    _going = true;
    await follow();
  }

  // ---------------------------------------------------------------- what's in other files

  /// Told once others' changes may be waiting in a store that takes its time ([waiting]).
  void Function()? onWaiting;

  /// Whether something in [stores] may have changed since it was noted.
  bool get unnoted => _going && stores.any((s) => _noted[s] != s.stamp);

  final _noted = <SyncedStore, Object>{};
  final _oneNote = Pool(1);

  /// Being followed now ([followThing]): half done, it would be noted as the user's own change.
  final _held = <({String kind, String id})>{};
  var _going = false;

  /// Notes what changed in [stores]. False when one couldn't be saved, and so wasn't noted.
  Future<bool> note() => _oneNote.run(() async {
        var all = true;
        for (final s in stores) {
          while (_going && _noted[s] != s.stamp) {
            final stamp = s.stamp;
            final things = s.things, off = s.off, held = {..._held};
            if (!await s.save()) {
              all = false;
              break;
            }
            // Only the first look tells a file that was lost from one the user emptied.
            await shelf.db.change(_noteThings, (things: things, off: off, held: held, whole: s.whole || _noted.containsKey(s)));
            _noted[s] = stamp;
          }
        }
        return all;
      });

  /// Has [stores] follow what other devices changed, those that can [SyncedStore.atOnce].
  Future<void> follow() async {
    if (!_going) return;
    await _follow();
    onWaiting?.call();
  }

  Future<void> _follow() async {
    // Once to put it there and once to see that it is; more when the user was at it meanwhile.
    for (var i = 0; i < 5; i++) {
      if (!await note()) return;
      var moved = false;
      for (final s in stores.where((s) => s.atOnce)) {
        final stamp = _noted[s], kinds = {for (final e in s.things.entries) e.key: e.value is List};
        final want = await shelf.db.read(_wantedThings, kinds);
        if (want.isEmpty) continue;
        moved = true;
        if (stamp == s.stamp) s.put(want);
      }
      if (!moved) return;
    }
  }

  /// What the others changed in a store that needs time to follow, until [followThing].
  Future<List<Waiting>> waiting(SyncedStore s) async {
    if (!_going) return const [];
    await note();
    if (!_going) return const [];
    return shelf.db.read(_waitingThings, s.things.keys.toSet());
  }

  /// Follows [w] in [s] with [how], which gives why it couldn't, or null; so does this. What [s] has
  /// of it afterwards is what this device has, as far as it follows.
  Future<String?> followThing(SyncedStore s, Waiting w, Future<String?> Function() how) async {
    final id = (kind: w.kind, id: w.id);
    _held.add(id);
    try {
      if (await how() case final why?) return why;
      // Now: whatever the user does to it from here on is a change of theirs.
      final here = (s.things[w.kind] as Map?)?[w.id];
      // Among the notes, so that none that looked before this lands after it. In its file first: one
      // noted as here and then missing would look removed by the user.
      await _oneNote.run(() async {
        if (!_going || !await s.save()) return;
        await shelf.db.change(_followedThing, (was: w, here: here));
      });
      return null;
    } finally {
      _held.remove(id);
    }
  }

  /// What the others removed stays here, and comes back there.
  Future<void> keepThing(Waiting w) async {
    if (_going) await shelf.db.change(_keepThing, (kind: w.kind, id: w.id));
  }

  /// Forgets every note, with what was removed.
  Future<void> stop() {
    _going = false;
    return _oneNote.run(() async {
      _noted.clear();
      await shelf.db.change(_stop, null);
    });
  }

  /// Goes up when more is carried than before: what others said earlier is read again then.
  static const carries = 2;

  /// This file's own name, and what [changes] would give as where to go on from.
  Future<({String device, int last})> place() async {
    await _written();
    return shelf.db.read(_place, null);
  }

  /// What changed after [since] (0: everything), for another device's [take], and where to go on
  /// from.
  Future<({Uint8List bytes, int upTo})> changes({int since = 0}) async {
    await _written();
    return Telemetry.span('sync.changes', () => shelf.db.read(_pack, since));
  }

  /// Another device's [changes]. [joining]: this device is new to the others, so theirs are added to
  /// what's here and nothing goes. A [FormatException] when it isn't whole, or [WrongClock]; nothing
  /// changes then. [removals]: the user agreed to what it removes. [keep]: they didn't, so those
  /// titles stay, and come back on the others.
  Future<Taken> take(Uint8List theirs, {bool joining = false, bool removals = false, bool keep = false}) async {
    final now = DateTime.now(), series = await _seriesIn(theirs, now);
    final readings = history.settings.b('priv.history');
    final taken = await Telemetry.span('sync.take', () => shelf.followThere(
          () => history.changeThere(_take, (theirs: theirs, at: now, joining: joining, removals: removals, keep: keep, readings: readings), series),
          (r) => r.titles,
        ));
    if (taken.cleared) {
      history.onCleared?.call();
      await history.reload();
    }
    if (!taken.refused) await follow();
    return taken;
  }

  // Read whole here first, so nothing is started with one that's damaged; and not on this isolate,
  // where a big library's would hold up the screen.
  static Future<Set<String>> _seriesIn(Uint8List theirs, DateTime now) => Isolate.run(() => _Pack.read(theirs, now).series);

  Future<void> _written() async {
    await history.settled();
    await shelf.db.flush();
    await note();
  }
}

String _newDevice() {
  final r = Random.secure();
  return [for (var i = 0; i < 16; i++) r.nextInt(16).toRadixString(16)].join();
}

// ---------------------------------------------------------------- what's noted

// `at`, `by`: when something last changed (microseconds since the epoch, never before what it was
// last or what was seen of other devices, whatever this one's clock says) and on which device.
// `seq` is the order things changed in this file. A reading's three are where it was left, whether
// it's read (`done`) and whether it's off History's list (`hid`).
const _tables = [
  '''CREATE TABLE sync_state (device TEXT NOT NULL, seen INTEGER NOT NULL DEFAULT 0, last INTEGER NOT NULL DEFAULT 0,
    quiet INTEGER NOT NULL DEFAULT 0, cleared INTEGER NOT NULL DEFAULT 0, cleared_by TEXT NOT NULL DEFAULT '', cleared_seq INTEGER NOT NULL DEFAULT 0)''',
  '''CREATE TABLE sync_readings (series TEXT NOT NULL, chapter TEXT NOT NULL,
    gone INTEGER NOT NULL DEFAULT 0, at INTEGER NOT NULL, by TEXT NOT NULL,
    done INTEGER NOT NULL DEFAULT 0, done_at INTEGER NOT NULL DEFAULT 0, done_by TEXT NOT NULL DEFAULT '',
    hid INTEGER NOT NULL DEFAULT 0, hid_at INTEGER NOT NULL DEFAULT 0, hid_by TEXT NOT NULL DEFAULT '',
    seq INTEGER NOT NULL, PRIMARY KEY (series, chapter)) WITHOUT ROWID''',
  '''CREATE TABLE sync_titles (key TEXT PRIMARY KEY, gone INTEGER NOT NULL DEFAULT 0, at INTEGER NOT NULL, by TEXT NOT NULL,
    cats_at INTEGER NOT NULL, cats_by TEXT NOT NULL, seq INTEGER NOT NULL) WITHOUT ROWID''',
  // `value` is the category as the library's header has it, without [_ofDevice]; id '' has their order.
  '''CREATE TABLE sync_categories (id TEXT PRIMARY KEY, value TEXT NOT NULL, gone INTEGER NOT NULL DEFAULT 0,
    at INTEGER NOT NULL, by TEXT NOT NULL, seq INTEGER NOT NULL) WITHOUT ROWID''',
  'CREATE INDEX sync_readings_seq ON sync_readings (seq)',
  'CREATE INDEX sync_titles_seq ON sync_titles (seq)',
];

const _triggers = ['sync_read_new', 'sync_read_changed', 'sync_read_gone', 'sync_title_new', 'sync_title_moved', 'sync_title_gone', 'sync_head', 'sync_cleared'];

/// What a category keeps to its device.
const _ofDevice = ['id', 'display', 'autoDownload', 'imports'];

const _clock = "CAST(unixepoch('subsec') * 1000 AS INTEGER) * 1000";
const _now = 'max($_clock, seen + 1)';
const _loud = '(SELECT quiet FROM sync_state) = 0';
const _next = 'UPDATE sync_state SET last = last + 1';

String _done(String r) => '($r.marked OR $r.read OR ($r.pages > 0 AND $r.page >= $r.pages - 1))';
const _placeMoved = '(old.page, old.spot, old.at, old.marked) IS NOT (new.page, new.spot, new.at, new.marked)';

String get _category => "json_remove(c.value, ${[for (final k in _ofDevice) "'\$.$k'"].join(', ')})";

List<String> get _makeTriggers => [
      '''CREATE TRIGGER sync_read_new AFTER INSERT ON history WHEN $_loud BEGIN
        $_next;
        INSERT INTO sync_readings (series, chapter, at, by, done, done_at, done_by, hid, hid_at, hid_by, seq)
          SELECT new.series, new.chapter, $_now, device, ${_done('new')}, iif(${_done('new')}, $_now, 0), iif(${_done('new')}, device, ''),
            new.hidden, iif(new.hidden, $_now, 0), iif(new.hidden, device, ''), last FROM sync_state WHERE true
          ON CONFLICT (series, chapter) DO UPDATE SET gone = 0, at = max(excluded.at, sync_readings.at + 1), by = excluded.by,
            done = max(done, excluded.done), done_at = iif(excluded.done, max(excluded.done_at, done_at + 1), done_at), done_by = iif(excluded.done, excluded.done_by, done_by),
            hid = excluded.hid, hid_at = iif(excluded.hid, max(excluded.hid_at, hid_at + 1), hid_at), hid_by = iif(excluded.hid, excluded.hid_by, hid_by), seq = excluded.seq;
      END''',
      // A chapter read once and opened again stays read, so an update never takes that back (one can
      // come from a page that was open when another device's reading came in): marking it unread
      // deletes the row.
      '''CREATE TRIGGER sync_read_changed AFTER UPDATE ON history
        WHEN $_loud AND ($_placeMoved OR old.hidden IS NOT new.hidden OR (${_done('new')} AND NOT ${_done('old')})) BEGIN
        $_next;
        UPDATE sync_readings SET
            at = iif($_placeMoved, max($_now, at + 1), at), by = iif($_placeMoved, device, by),
            done = max(done, ${_done('new')}),
            done_at = iif(${_done('new')} AND NOT done, max($_now, done_at + 1), done_at), done_by = iif(${_done('new')} AND NOT done, device, done_by),
            hid = new.hidden,
            hid_at = iif(old.hidden IS NOT new.hidden OR (new.hidden AND $_placeMoved), max($_now, hid_at + 1, at + 1), hid_at),
            hid_by = iif(old.hidden IS NOT new.hidden OR (new.hidden AND $_placeMoved), device, hid_by),
            seq = last
          FROM sync_state WHERE series = new.series AND chapter = new.chapter;
        UPDATE history SET read = 1 WHERE series = new.series AND chapter = new.chapter AND NOT ${_done('new')}
          AND EXISTS (SELECT 1 FROM sync_readings s WHERE s.series = new.series AND s.chapter = new.chapter AND s.done);
      END''',
      '''CREATE TRIGGER sync_read_gone AFTER DELETE ON history WHEN $_loud BEGIN
        $_next;
        UPDATE sync_readings SET gone = 1, at = max($_now, at + 1), by = device, done = 0, done_at = max($_now, done_at + 1), done_by = device,
            hid = 0, hid_at = max($_now, hid_at + 1), hid_by = device, seq = last
          FROM sync_state WHERE series = old.series AND chapter = old.chapter;
      END''',
      '''CREATE TRIGGER sync_title_new AFTER INSERT ON titles WHEN $_loud BEGIN
        $_next;
        INSERT INTO sync_titles (key, at, by, cats_at, cats_by, seq) SELECT new.key, $_now, device, $_now, device, last FROM sync_state WHERE true
          ON CONFLICT (key) DO UPDATE SET gone = 0, at = max(excluded.at, sync_titles.at + 1), by = excluded.by,
            cats_at = max(excluded.cats_at, sync_titles.cats_at + 1), cats_by = excluded.cats_by, seq = excluded.seq;
      END''',
      '''CREATE TRIGGER sync_title_moved AFTER UPDATE ON titles WHEN $_loud AND old.categories IS NOT new.categories BEGIN
        $_next;
        UPDATE sync_titles SET cats_at = max($_now, cats_at + 1), cats_by = device, seq = last FROM sync_state WHERE key = new.key;
      END''',
      '''CREATE TRIGGER sync_title_gone AFTER DELETE ON titles WHEN $_loud BEGIN
        $_next;
        UPDATE sync_titles SET gone = 1, at = max($_now, at + 1), by = device, seq = last FROM sync_state WHERE key = old.key;
      END''',
      '''CREATE TRIGGER sync_head AFTER INSERT ON meta WHEN new.key = 'library' AND $_loud BEGIN
        $_next;
        ${_noteCategories("new.value", at: _now)};
        UPDATE sync_categories SET gone = 1, at = max($_now, at + 1), by = device, seq = last FROM sync_state
          WHERE id != '' AND NOT gone AND id NOT IN (SELECT json_extract(c.value, '\$.id') FROM json_each(new.value, '\$.categories') c);
        ${_noteOrder("new.value", at: _now)};
      END''',
      // History was cleared: one note says so, instead of one per chapter that was read.
      '''CREATE TRIGGER sync_cleared AFTER INSERT ON meta WHEN new.key = '$clearedMark' AND $_loud BEGIN
        $_next;
        UPDATE sync_state SET cleared = max($_now, cleared + 1, (SELECT coalesce(max(max(at, done_at, hid_at)), 0) + 1 FROM sync_readings)),
          cleared_by = device, cleared_seq = last;
        UPDATE sync_state SET seen = cleared;
        DELETE FROM sync_readings;
      END''',
    ];

String _noteCategories(String head, {required String at}) => '''INSERT INTO sync_categories (id, value, at, by, seq)
          SELECT json_extract(c.value, '\$.id'), $_category, $at, device, last FROM sync_state, json_each($head, '\$.categories') c WHERE true
          ON CONFLICT (id) DO UPDATE SET value = excluded.value, gone = 0, at = max(excluded.at, sync_categories.at + 1), by = excluded.by, seq = excluded.seq
            WHERE sync_categories.gone OR sync_categories.value IS NOT excluded.value''';

String _noteOrder(String head, {required String at}) => '''INSERT INTO sync_categories (id, value, at, by, seq)
          SELECT '', (SELECT json_group_array(json_extract(c.value, '\$.id')) FROM json_each($head, '\$.categories') c), $at, device, last FROM sync_state WHERE true
          ON CONFLICT (id) DO UPDATE SET value = excluded.value, at = max(excluded.at, sync_categories.at + 1), by = excluded.by, seq = excluded.seq
            WHERE sync_categories.value IS NOT excluded.value''';

({String device, int last}) _place(Database db, Object? _) {
  final r = db.select('SELECT device, last FROM sync_state').first;
  return (device: r['device'] as String, last: r['last'] as int);
}

String? _device(Database db, Object? _) => db.select("SELECT 1 FROM sqlite_master WHERE name = 'sync_state'").isEmpty
    ? null
    : db.select('SELECT device FROM sync_state').first.columnAt(0) as String;

void _start(Database db, String device) {
  _thingsTables.forEach(db.execute);
  if (_device(db, null) != null) return;
  _tables.forEach(db.execute);
  db.execute('INSERT INTO sync_state (device) VALUES (?)', [device]);
  final done = _done('h');
  // What was there says itself when: a chapter by when it was read, a title by when it was added.
  db.execute('''INSERT INTO sync_readings (series, chapter, at, by, done, done_at, done_by, hid, hid_at, hid_by, seq)
    SELECT series, chapter, min(h.at, $_clock), device, $done, iif($done, min(h.at, $_clock), 0), iif($done, device, ''),
      hidden, iif(hidden, min(h.at, $_clock), 0), iif(hidden, device, ''), 1 FROM history h, sync_state''');
  db.execute('INSERT INTO sync_titles (key, at, by, cats_at, cats_by, seq) SELECT key, min(added, $_clock), device, min(added, $_clock), device, 1 FROM titles, sync_state');
  db.execute('UPDATE sync_state SET last = 1');
  if (readMeta(db, 'library') case final head?) {
    db.execute(_noteCategories('?1', at: '1'), [head]);
    db.execute(_noteOrder('?1', at: '1'), [head]);
  }
  _makeTriggers.forEach(db.execute);
}

void _stop(Database db, Object? _) {
  for (final t in _triggers) {
    db.execute('DROP TRIGGER IF EXISTS $t');
  }
  for (final t in const ['state', 'readings', 'titles', 'categories', 'things']) {
    db.execute('DROP TABLE IF EXISTS sync_$t');
  }
}

// ---------------------------------------------------------------- between devices

/// Gzipped JSON:
/// ```
/// {"format": "hon-sync", "version": 1, "device": …, "upTo": seq, "cleared": [at, by],
///  "readings": [{"series", "chapter", "at", "by", "done": [yes, at, by], "hid": [yes, at, by],
///                "row": {…}}], "details": {series: {…}},
///  "titles": [{"key", "at", "by", "cats": [[ids], at, by], "added", "gallery"}],
///  "categories": [{"id", "at", "by", "value": …}],
///  "things": [{"kind", "id", "at", "by", "value": …}]}
/// ```
/// A reading without `row`, a title without `gallery` and a category or thing
/// without `value` were removed.
/// The user's own files (source `local`) are only on their device, and stay out.
const _format = 'hon-sync', _version = 1;

/// What one may unpack to.
const _maxUnpacked = 512 << 20;

const _notLocal = "NOT LIKE 'local:%'";

({Uint8List bytes, int upTo}) _pack(Database db, int since) {
  final j = _changes(db, since);
  return (bytes: gzip.encode(JsonUtf8Encoder().convert(j)) as Uint8List, upTo: j['upTo'] as int);
}

Map<String, dynamic> _changes(Database db, int since) {
  final state = db.select('SELECT * FROM sync_state').first;
  final readings = [
    for (final r in db.select('''SELECT s.series AS s_series, s.chapter AS s_chapter, s.at AS s_at, s.*, h.page, h.at AS read_at, h.pages, h.title, h.number, h.posted, h.gallery, h.marked, h.spot
        FROM sync_readings s LEFT JOIN history h USING (series, chapter) WHERE s.seq > ? AND s.series $_notLocal ORDER BY s.seq''', [since]))
      {
        'series': r['s_series'], 'chapter': r['s_chapter'], 'at': r['s_at'], 'by': r['by'],
        if (r['done_at'] != 0) 'done': [r['done'], r['done_at'], r['done_by']],
        if (r['hid_at'] != 0) 'hid': [r['hid'], r['hid_at'], r['hid_by']],
        if (r['gone'] == 0 && r['page'] != null)
          'row': {
            'page': r['page'], 'at': r['read_at'], 'pages': r['pages'], 'title': r['title'], 'number': ?r['number'], 'posted': ?r['posted'], 'within': ?r['spot'],
            if (r['marked'] != 0) 'marked': true,
            if (r['gallery'] case final String g) 'gallery': jsonDecode(g),
          },
      },
  ];
  final described = {for (final r in readings) if (r['row'] != null) r['series'] as String};
  final details = db.prepare('SELECT details FROM series WHERE key = ?');
  try {
    return {
      'format': _format, 'version': _version, 'device': state['device'], 'upTo': state['last'],
      if (state['cleared'] != 0 && (state['cleared_seq'] as int) > since) 'cleared': [state['cleared'], state['cleared_by']],
      'readings': readings,
      'details': {for (final s in described) for (final d in details.select([s])) s: jsonDecode(d.columnAt(0) as String)},
      'titles': [
        for (final r in db.select('SELECT s.*, t.categories, t.added, t.details FROM sync_titles s LEFT JOIN titles t USING (key) WHERE s.seq > ? AND s.key $_notLocal ORDER BY s.seq', [since]))
          {
            'key': r['key'], 'at': r['at'], 'by': r['by'],
            if (r['gone'] == 0 && r['details'] != null) ...{
              'cats': [r['categories'] == '' ? const [] : jsonDecode(r['categories'] as String), r['cats_at'], r['cats_by']],
              'added': r['added'],
              'gallery': jsonDecode(r['details'] as String),
            },
          },
      ],
      'categories': [
        for (final r in db.select('SELECT * FROM sync_categories WHERE seq > ? ORDER BY seq', [since]))
          {'id': r['id'], 'at': r['at'], 'by': r['by'], if (r['gone'] == 0) 'value': jsonDecode(r['value'] as String)},
      ],
      'things': _thingsSince(db, since),
    };
  } finally {
    details.close();
  }
}

/// When something changed, and on which device: what decides between two.
class _Stamp implements Comparable<_Stamp> {
  const _Stamp(this.at, this.by);
  final int at;
  final String by;
  static const never = _Stamp(0, '');

  bool operator >(_Stamp o) => compareTo(o) > 0;
  @override
  bool operator ==(Object o) => o is _Stamp && o.at == at && o.by == by;
  @override
  int get hashCode => Object.hash(at, by);
  @override
  int compareTo(_Stamp o) => at != o.at ? at.compareTo(o.at) : by.compareTo(o.by);
}

typedef _Mark = ({bool yes, _Stamp when});
typedef _Reading = ({String series, String chapter, _Stamp when, _Mark done, _Mark hid, List<Object?>? row});
typedef _Title = ({String key, _Stamp when, List<String> cats, _Stamp catsWhen, ShelfEntry? entry});
typedef _Category = ({String id, _Stamp when, Object? value});

/// Another device's changes, all of it read and checked before anything here changes.
class _Pack {
  _Pack(this.cleared, this.readings, this.details, this.titles, this.categories, this.things, this.latest);
  final _Stamp cleared;
  final List<_Reading> readings;
  final Map<String, String> details;
  final List<_Title> titles;
  final List<_Category> categories;
  final List<_Thing> things;
  final int latest;

  Set<String> get series => {for (final r in readings) r.series};

  factory _Pack.read(Uint8List theirs, DateTime now) {
    final bytes = theirs.length > 2 && theirs[0] == 0x1f && theirs[1] == 0x8b ? gunzip(theirs, _maxUnpacked) : null;
    if (bytes == null) throw const FormatException('Damaged or incomplete');
    final j = jsonDecode(utf8.decode(bytes));
    if (j is! Map<String, dynamic> || j['format'] != _format || j['version'] is! int) throw const FormatException('Not from Hon');
    if (j['version'] as int > _version) throw FormatException(tr('It was made by a newer version of Hon'));
    // Clocks a little apart are ordinary; a day is a wrong date.
    final limit = now.add(const Duration(days: 1)).microsecondsSinceEpoch;
    var latest = 0;
    _Stamp stamp(Object? at, Object? by) {
      final s = _Stamp(at as int, by as String);
      if (s.at < 0) throw const FormatException('A time before 1970');
      if (s.at > limit) throw WrongClock();
      latest = max(latest, s.at);
      return s;
    }

    _Mark mark(Object? m) => m == null ? (yes: false, when: _Stamp.never) : (yes: (m as List)[0] == 1, when: stamp(m[1], m[2]));
    Map<String, dynamic> map(Object? m) => (m as Map).cast<String, dynamic>();
    String gallery(Object? g) => jsonEncode(Gallery.fromJson(map(g)).toJson());
    try {
      return _Pack(
        j['cleared'] == null ? _Stamp.never : stamp((j['cleared'] as List)[0], (j['cleared'] as List)[1]),
        [
          for (final r in (j['readings'] as List).cast<Map>())
            (
              series: r['series'] as String, chapter: r['chapter'] as String, when: stamp(r['at'], r['by']), done: mark(r['done']), hid: mark(r['hid']),
              row: r['row'] == null ? null : _row(r['series'] as String, r['chapter'] as String, map(r['row']), gallery),
            ),
        ],
        {
          for (final MapEntry(:key, :value) in map(j['details']).entries)
            if (Gallery.fromJson(map(value)).seriesKey == key) key: jsonEncode(value),
        },
        [
          for (final t in (j['titles'] as List).cast<Map>()) _title(t, stamp),
        ],
        [
          for (final c in (j['categories'] as List).cast<Map>()) _checked((id: c['id'] as String, when: stamp(c['at'], c['by']), value: c['value'])),
        ],
        [for (final t in (j['things'] as List? ?? const []).cast<Map>()) _readThing(t, stamp)],
        latest,
      );
    } on TypeError {
      throw const FormatException('Damaged or incomplete');
    } on RangeError {
      throw const FormatException('Damaged or incomplete');
    }
  }

  static List<Object?> _row(String series, String chapter, Map<String, dynamic> r, String Function(Object?) gallery) => [
        series, chapter, r['page'] as int, r['at'] as int, r['pages'] as int, r['title'] as String, (r['number'] as num?)?.toDouble(), r['posted'] as String?,
        r['gallery'] == null ? null : gallery(r['gallery']), r['marked'] == true ? 1 : 0, 0, 0, (r['within'] as num?)?.toDouble(),
      ];

  static _Title _title(Map t, _Stamp Function(Object?, Object?) stamp) {
    final key = t['key'] as String, when = stamp(t['at'], t['by']);
    if (t['gallery'] == null) return (key: key, when: when, cats: const [], catsWhen: _Stamp.never, entry: null);
    final [ids as List, at, by] = t['cats'] as List;
    final g = Gallery.fromJson((t['gallery'] as Map).cast<String, dynamic>());
    if (g.seriesKey != key) throw const FormatException('A title under another key');
    return (key: key, when: when, cats: [...ids.cast<String>()], catsWhen: stamp(at, by), entry: ShelfEntry(g, DateTime.fromMicrosecondsSinceEpoch(t['added'] as int)));
  }

  static _Category _checked(_Category c) {
    if (c.value case final v?) c.id.isEmpty ? (v as List).cast<String>().forEach((_) {}) : (v as Map)['name'] as String;
    return c;
  }
}

// More than this many titles, rules or extensions at once, and more than a quarter of them, is asked
// about first.
const _many = 10;

typedef _Job = ({Uint8List theirs, DateTime at, bool joining, bool removals, bool keep, bool readings});

Taken _take(Database db, _Job job) {
  final pack = _Pack.read(job.theirs, job.at);
  final t = _Taking(db, job, pack)..titles();
  final things = _TakingThings(db, job, pack.things);
  final removes = (titles: t.removed, rules: things.removed('rules'), extensions: things.removed('extensions'));
  if (t.many || (things.many && !job.removals && !job.keep)) return (added: 0, removes: removes, readings: 0, refused: true, cleared: false, series: const {}, titles: const {});
  db.execute('UPDATE sync_state SET quiet = 1, seen = max(seen, ?)', [pack.latest]);
  t.write();
  things.write();
  final cleared = t.clear();
  if (job.readings) t.readings();
  t.categories();
  db.execute('UPDATE sync_state SET quiet = 0');
  return (added: t.added, removes: removes, readings: t.read, refused: false, cleared: cleared, series: t.series, titles: t.changed);
}

class _Taking {
  _Taking(this.db, this.job, this.pack);
  final Database db;
  final _Job job;
  final _Pack pack;

  int added = 0, removed = 0, read = 0;
  final changed = <String>{}, series = <String>{};
  final _writes = <void Function()>[];

  /// Now, by this device: later than anything it has seen, and than what it had there ([had]).
  _Stamp now(_Stamp had) => _nowOn(db, had);

  int seq() => _nextSeq(db);

  bool get many => !job.removals && removed > _many && removed * 4 > (db.select('SELECT count(*) FROM titles').first.columnAt(0) as int);

  /// Works out what becomes of each title; [write] does it.
  void titles() {
    for (final t in pack.titles) {
      final s = db.select('SELECT * FROM sync_titles WHERE key = ?', [t.key]).firstOrNull;
      final row = db.select('SELECT categories FROM titles WHERE key = ?', [t.key]).firstOrNull;
      final at = s == null ? _Stamp.never : _Stamp(s['at'] as int, s['by'] as String);
      final catsAt = s == null ? _Stamp.never : _Stamp(s['cats_at'] as int, s['cats_by'] as String);
      final newer = t.when > at, newerCats = t.catsWhen > catsAt;
      if (!newer && !newerCats) continue;
      final entry = t.entry, here = row != null;
      final mine = here && row['categories'] != '' ? (jsonDecode(row['categories'] as String) as List).cast<String>() : const <String>[];

      if (job.joining && here) {
        // Kept, and told to the others as of now.
        final both = {...mine, ...t.cats}.toList();
        _writes.add(() {
          _setCats(t.key, both);
          _note(t.key, gone: false, when: entry == null || !newer ? now(at) : t.when, cats: both.length == t.cats.length && newerCats ? t.catsWhen : now(catsAt));
        });
        changed.add(t.key);
        continue;
      }
      final gone = newer ? entry == null : !here;
      if (gone && here && job.keep) {
        _writes.add(() => _note(t.key, gone: false, when: now(t.when), cats: catsAt));
        continue;
      }
      if (gone && here) removed++;
      if (!gone && !here) added++;
      if (gone != !here || (!gone && newerCats)) changed.add(t.key);
      _writes.add(() {
        if (gone) {
          db.execute('DELETE FROM titles WHERE key = ?', [t.key]);
        } else {
          if (!here) runOps(db, [insertTitle(entry!)]);
          // Its categories went with it here, whatever is noted of when they changed.
          if (newerCats || !here) _setCats(t.key, t.cats);
        }
        _note(t.key, gone: gone, when: newer ? t.when : at, cats: newerCats || gone || here || t.catsWhen == catsAt ? (newerCats ? t.catsWhen : catsAt) : now(catsAt));
      });
    }
  }

  void write() => _writes.forEach(_run);
  static void _run(void Function() f) => f();

  void _setCats(String key, List<String> ids) => db.execute('UPDATE titles SET categories = ? WHERE key = ?', [ids.isEmpty ? '' : jsonEncode(ids), key]);

  void _note(String key, {required bool gone, required _Stamp when, required _Stamp cats}) => db.execute(
      'INSERT OR REPLACE INTO sync_titles (key, gone, at, by, cats_at, cats_by, seq) VALUES (?, ?, ?, ?, ?, ?, ?)', [key, gone ? 1 : 0, when.at, when.by, cats.at, cats.by, seq()]);

  _Stamp get _clearedAt => switch (db.select('SELECT cleared, cleared_by FROM sync_state').first) { final r => _Stamp(r['cleared'] as int, r['cleared_by'] as String) };

  /// History was cleared elsewhere, later than here: what was read until then goes.
  bool clear() {
    final c = pack.cleared;
    if (!(c > _clearedAt)) return false;
    db.execute('UPDATE sync_state SET cleared = ?, cleared_by = ?, cleared_seq = ?', [c.at, c.by, seq()]);
    if (job.joining) {
      db.execute('UPDATE sync_readings SET at = ?, seq = ? WHERE at <= ?', [c.at + 1, seq(), c.at]);
      return false;
    }
    db
      ..execute('DELETE FROM history WHERE (series, chapter) IN (SELECT series, chapter FROM sync_readings WHERE at <= ?)', [c.at])
      ..execute('DELETE FROM sync_readings WHERE at <= ?', [c.at])
      ..execute('UPDATE history SET read = 0 WHERE (series, chapter) IN (SELECT series, chapter FROM sync_readings WHERE done AND done_at <= ?)', [c.at])
      ..execute("UPDATE sync_readings SET done = 0, done_at = 0, done_by = '' WHERE done_at <= ?", [c.at])
      ..execute('DELETE FROM series WHERE key NOT IN (SELECT series FROM history)')
      ..execute(forgetImported)
      ..execute(forgetUndone)
      ..execute(staleAll);
    return true;
  }

  static const _row = 'series, chapter, page, at, pages, title, number, posted, gallery, marked, hidden, read, spot';

  void readings() {
    final cleared = _clearedAt.at;
    final noted = db.prepare('SELECT * FROM sync_readings WHERE series = ? AND chapter = ?');
    final had = db.prepare('SELECT $_row FROM history WHERE series = ? AND chapter = ?');
    final put = db.prepare('INSERT OR REPLACE INTO history ($_row) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
    final note = db.prepare('INSERT OR REPLACE INTO sync_readings (series, chapter, gone, at, by, done, done_at, done_by, hid, hid_at, hid_by, seq) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
    try {
      for (final r in pack.readings) {
        if (r.when.at <= cleared) continue;
        final id = [r.series, r.chapter], s = noted.select(id).firstOrNull;
        _Mark mine(String k) => s == null ? (yes: false, when: _Stamp.never) : (yes: s[k] == 1, when: _Stamp(s['${k}_at'] as int, s['${k}_by'] as String));
        var at = s == null ? _Stamp.never : _Stamp(s['at'] as int, s['by'] as String);
        var done = mine('done'), hid = mine('hid');
        final here = had.select(id).firstOrNull;
        List<Object?>? row = here == null ? null : [...here.values];
        final moved = r.when > at, redone = r.done.when > done.when && r.done.when.at > cleared, rehid = r.hid.when > hid.when;
        if (!moved && !redone && !rehid) continue;
        final keep = job.joining && here != null;
        if (moved) {
          if (keep && r.row == null) {
            at = now(at);
          } else {
            (at, row) = (r.when, r.row == null ? null : [...r.row!]);
          }
        }
        if (redone) done = keep && done.yes && !r.done.yes ? (yes: true, when: now(done.when)) : r.done;
        if (rehid) hid = r.hid;
        if (row != null) {
          final page = row[2] as int, pages = row[4] as int, marked = row[9] != 0;
          // Read again since it was taken off the list: it's back on it.
          row[10] = hid.yes && hid.when.at >= at.at ? 1 : 0;
          row[11] = done.yes && !marked && !(pages > 0 && page >= pages - 1) ? 1 : 0;
          put.execute(row);
        } else if (here != null) {
          db.execute('DELETE FROM history WHERE series = ? AND chapter = ?', id);
        }
        note.execute([...id, row == null ? 1 : 0, at.at, at.by, done.yes ? 1 : 0, done.when.at, done.when.by, hid.yes ? 1 : 0, hid.when.at, hid.when.by, seq()]);
        read++;
        series.add(r.series);
      }
    } finally {
      for (final st in [noted, had, put, note]) {
        st.close();
      }
    }
    for (final s in series) {
      if (pack.details[s] case final d?) db.execute('INSERT INTO series (key, details) VALUES (?, ?) ON CONFLICT (key) DO NOTHING', [s, d]);
      db.execute(staleSeries, [s]);
    }
  }

  void categories() {
    var news = false;
    for (final c in pack.categories) {
      final s = db.select('SELECT at, by, gone, value FROM sync_categories WHERE id = ?', [c.id]).firstOrNull;
      if (s != null && !(c.when > _Stamp(s['at'] as int, s['by'] as String))) continue;
      final kept = job.joining && c.id.isNotEmpty && c.value == null && s != null && s['gone'] == 0;
      final when = kept ? now(c.when) : c.when;
      db.execute('INSERT OR REPLACE INTO sync_categories (id, value, gone, at, by, seq) VALUES (?, ?, ?, ?, ?, ?)',
          [c.id, kept ? s['value'] : jsonEncode(c.value), c.value == null && !kept ? 1 : 0, when.at, when.by, seq()]);
      news = true;
    }
    if (!news) return;
    _oneOfEachName();
    final head = switch (readMeta(db, 'library')) { null => <String, dynamic>{'version': Shelf.version}, final h => (jsonDecode(h) as Map).cast<String, dynamic>() };
    final here = {for (final c in head['categories'] as List? ?? const []) (c as Map)['id'] as String: c};
    final live = {for (final r in db.select("SELECT id, value FROM sync_categories WHERE NOT gone AND id != '' ORDER BY id")) r['id'] as String: jsonDecode(r['value'] as String) as Map};
    final order = db.select("SELECT value FROM sync_categories WHERE id = ''").firstOrNull;
    final ids = {if (order != null) ...(jsonDecode(order['value'] as String) as List).cast<String>().where(live.containsKey), ...live.keys};
    head['categories'] = [
      for (final id in ids) {'id': id, ...live[id]!, for (final k in _ofDevice.skip(1)) k: ?here[id]?[k]},
    ];
    db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['library', jsonEncode(head)]);
  }

  /// Two devices that each made a category of the same name have it once. Each works out the same,
  /// so they agree without asking.
  void _oneOfEachName() {
    final first = <String, String>{};
    for (final r in db.select("SELECT id, value, at, by FROM sync_categories WHERE NOT gone AND id != '' ORDER BY id").toList()) {
      final id = r['id'] as String, name = ((jsonDecode(r['value'] as String) as Map)['name'] as String).toLowerCase();
      final kept = first.putIfAbsent(name, () => id);
      if (kept == id) continue;
      final w = now(_Stamp(r['at'] as int, r['by'] as String));
      db.execute('UPDATE sync_categories SET gone = 1, at = ?, by = ?, seq = ? WHERE id = ?', [w.at, w.by, seq(), id]);
      for (final t in db.select("SELECT key, categories, cats_at, cats_by FROM titles JOIN sync_titles USING (key) WHERE categories != ''").toList()) {
        final cats = (jsonDecode(t['categories'] as String) as List).cast<String>(), key = t['key'] as String;
        if (!cats.contains(id)) continue;
        _setCats(key, {for (final c in cats) c == id ? kept : c}.toList());
        final moved = now(_Stamp(t['cats_at'] as int, t['cats_by'] as String));
        db.execute('UPDATE sync_titles SET cats_at = ?, cats_by = ?, seq = ? WHERE key = ?', [moved.at, moved.by, seq(), key]);
        changed.add(key);
      }
    }
  }
}
