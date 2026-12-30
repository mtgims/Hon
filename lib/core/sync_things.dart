part of 'sync.dart';

/// Things of the user's that aren't in hon.db, by kind: a list as it's ordered, or what each id is.
/// All plain JSON.
typedef Things = Map<String, Object>;

/// Where some of the user's things are kept, for [Sync] to carry.
abstract interface class SyncedStore {
  /// What it has of each kind it keeps, those that are switched off left out.
  Things get things;

  /// The kinds that stay on this device because the user wants that.
  Set<String> get off;

  /// Another when [things] or [off] may be.
  Object get stamp;

  /// Whether its file was read as it was last left. If not, what isn't in it wasn't removed.
  bool get whole;

  /// Writes it to its file, and says whether that worked: only what's in the file is noted.
  Future<bool> save();

  /// Takes the place of what it has of these kinds, at once. A store that needs time for it isn't
  /// asked: see [Sync.waiting].
  void put(Things all);

  bool get atOnce;
}

/// One thing another device changed that this one hasn't followed yet; without [value], it's gone.
typedef Waiting = ({String kind, String id, Object? value});

/// What [Sync.take] would take away.
typedef Removes = ({int titles, int rules, int extensions});

// `here`: what this device had when it was last noted, null when it had none. `took`: whether
// [value] was followed here. A kind's own row is under kind '' and never leaves the device: with
// it, the kind was noted before; its `here` is 'off' while the user keeps it to this device. A
// list's order is its id ''.
const _thingsTables = [
  '''CREATE TABLE IF NOT EXISTS sync_things (kind TEXT NOT NULL, id TEXT NOT NULL, value TEXT, gone INTEGER NOT NULL DEFAULT 0,
    at INTEGER NOT NULL, by TEXT NOT NULL, seq INTEGER NOT NULL, here TEXT, took INTEGER NOT NULL DEFAULT 1, PRIMARY KEY (kind, id)) WITHOUT ROWID''',
  'CREATE INDEX IF NOT EXISTS sync_things_seq ON sync_things (seq)',
];

_Stamp _nowOn(Database db, _Stamp had) {
  final r = db.select('SELECT $_now, device FROM sync_state').first;
  return _Stamp(max(had.at + 1, r.columnAt(0) as int), r.columnAt(1) as String);
}

int _nextSeq(Database db) {
  db.execute(_next);
  return db.select('SELECT last FROM sync_state').first.columnAt(0) as int;
}

class _Thing {
  _Thing(this.kind, this.id, {this.value, this.gone = false, this.when = _Stamp.never, this.here});
  _Thing.of(Row r)
      : kind = r['kind'] as String, id = r['id'] as String, value = r['value'] as String?, gone = r['gone'] == 1,
        when = _Stamp(r['at'] as int, r['by'] as String), here = r['here'] as String?, took = r['took'] == 1;
  final String kind, id;
  String? value, here;
  bool gone, took = true;
  _Stamp when;
  var _said = false, _touched = false;

  /// This device says so, as of [now].
  void say(String? to, _Stamp now) {
    value = to;
    gone = to == null;
    when = now;
    _said = true;
  }

  void saw(String? now, {required bool followed}) {
    if (here == now && took == followed) return;
    here = now;
    took = followed;
    _touched = true;
  }
}

class _ThingRows {
  _ThingRows(this.db, String kind) : all = {for (final r in db.select('SELECT * FROM sync_things WHERE kind = ?', [kind])) r['id'] as String: _Thing.of(r)};
  final Database db;
  final Map<String, _Thing> all;

  Iterable<_Thing> get items => all.values.where((t) => t.id.isNotEmpty);

  /// The live ones as every device orders them.
  List<_Thing> get inOrder {
    final live = {for (final id in items.where((t) => !t.gone).map((t) => t.id).toList()..sort()) id};
    return [for (final id in {...ids(all['']?.value).where(live.contains), ...live}) all[id]!];
  }

  static List<String> ids(String? order) => order == null ? const [] : (jsonDecode(order) as List).cast<String>();

  void write() {
    for (final t in all.values) {
      if (!t._said && !t._touched) continue;
      if (t._said) {
        db.execute('INSERT OR REPLACE INTO sync_things (kind, id, value, gone, at, by, seq, here, took) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [t.kind, t.id, t.value, t.gone ? 1 : 0, t.when.at, t.when.by, _nextSeq(db), t.here, t.took ? 1 : 0]);
      } else {
        db.execute('UPDATE sync_things SET here = ?, took = ? WHERE kind = ? AND id = ?', [t.here, t.took ? 1 : 0, t.kind, t.id]);
      }
    }
  }
}

String _idOf(String content) => '${sha256.convert(utf8.encode(content))}'.substring(0, 24);

/// What of two that each device had before they were linked: both, and [theirs] where they differ.
Object? _merged(Object? ours, Object? theirs) {
  if (ours is Map && theirs is Map) {
    return {...ours, for (final MapEntry(:key, :value) in theirs.entries) key: ours.containsKey(key) ? _merged(ours[key], value) : value};
  }
  if (ours is String && theirs is String && theirs.contains(',')) {
    final words = {for (final w in '$theirs,$ours'.split(',')) if (w.trim().isNotEmpty) w.trim()};
    return words.join(', ');
  }
  return theirs;
}

String _mergedText(String ours, String theirs) => jsonEncode(_merged(jsonDecode(ours), jsonDecode(theirs)));

/// Notes what changed in [a]'s things since they were last noted. With `whole` false, or for a kind
/// that's new here or was off, nothing counts as removed.
void _noteThings(Database db, ({Things things, Set<String> off, Set<({String kind, String id})> held, bool whole}) a) {
  final kinds = {for (final r in db.select("SELECT id, here FROM sync_things WHERE kind = ''")) r['id'] as String: r['here'] == 'off'};
  void mark(String kind, {required bool off}) =>
      db.execute("INSERT OR REPLACE INTO sync_things (kind, id, at, by, seq, here) VALUES ('', ?, 0, '', 0, ?)", [kind, off ? 'off' : 'on']);
  for (final kind in a.off) {
    if (kinds[kind] != true) mark(kind, off: true);
  }
  for (final MapEntry(key: kind, value: now) in a.things.entries) {
    final rows = _ThingRows(db, kind), adds = !a.whole || kinds[kind] != false;
    if (kinds[kind] != false) mark(kind, off: false);
    // What was there before any device said otherwise gives way to whatever one did say.
    final first = !kinds.containsKey(kind) ? _Stamp(1, _nowOn(db, _Stamp.never).by) : null;
    _Stamp stamp(_Stamp had) => first != null && had.at == 0 ? first : _nowOn(db, had);
    final held = {for (final h in a.held) if (h.kind == kind) h.id};
    now is List ? _noteList(rows, kind, [for (final x in now) jsonEncode(x)], stamp, adds: adds) : _noteEach(rows, kind, {for (final e in (now as Map).entries) e.key as String: jsonEncode(e.value)}, stamp, adds: adds, held: held);
    rows.write();
  }
}

void _noteEach(_ThingRows rows, String kind, Map<String, String> now, _Stamp Function(_Stamp) stamp, {required bool adds, required Set<String> held}) {
  for (final MapEntry(key: id, value: v) in now.entries) {
    if (held.contains(id)) continue;
    final t = rows.all[id];
    if (t == null) {
      rows.all[id] = _Thing(kind, id, here: v)..say(v, stamp(_Stamp.never));
    } else if (v == t.value && !t.gone) {
      t.saw(v, followed: true);
    } else if (adds && !t.gone && t.value != null) {
      if (v != t.here) {
        final both = _mergedText(v, t.value!);
        if (both != t.value) t.say(both, stamp(t.when));
        t.saw(v, followed: both == v);
      } else {
        t.saw(v, followed: false);
      }
    } else if (adds || v != t.here) {
      t
        ..say(v, stamp(t.when))
        ..saw(v, followed: true);
    }
  }
  _noteMissing(rows, {...now.keys, ...held}, stamp, adds: adds);
}

void _noteMissing(_ThingRows rows, Set<String> now, _Stamp Function(_Stamp) stamp, {required bool adds}) {
  for (final t in rows.items) {
    if (now.contains(t.id) || t.here == null) continue;
    if (adds) {
      t.saw(null, followed: t.gone);
    } else {
      if (!t.gone) t.say(null, stamp(t.when));
      t.saw(null, followed: true);
    }
  }
}

bool _same(List<String> a, List<String> b) => a.length == b.length && a.indexed.every((x) => b[x.$1] == x.$2);

void _noteList(_ThingRows rows, String kind, List<String> now, _Stamp Function(_Stamp) stamp, {required bool adds}) {
  final order = rows.all[''], was = _ThingRows.ids(order?.here), of = List<_Thing?>.filled(now.length, null);
  final free = {...rows.items}, agreed = rows.inOrder;
  // All as it should be: one's new text may be what another was, so nothing is guessed.
  if (_same(now, [for (final t in agreed) t.value!])) {
    of.setAll(0, agreed);
    free.removeAll(agreed);
  }
  void match(Iterable<_Thing> among, String? Function(_Thing) says) {
    final by = <String, List<_Thing>>{};
    for (final t in among) {
      if (says(t) case final s? when free.contains(t)) (by[s] ??= []).add(t);
    }
    for (final (i, v) in now.indexed) {
      final l = by[v];
      if (of[i] == null && l != null && l.isNotEmpty) free.remove(of[i] = l.removeAt(0));
    }
  }

  final before = [for (final id in was) ?rows.all[id]];
  if (adds) match(rows.inOrder, (t) => t.value);
  match({...before, ...rows.items}, (t) => t.here);
  // Followed, but Hon ended before it was noted.
  match(rows.inOrder, (t) => t.took ? null : t.value);
  if (!adds) {
    final at = <int?>[for (final t in of) t == null ? null : switch (before.indexOf(t)) { < 0 => null, final i => i }];
    // One that came from another device has no place in what was here before.
    final out = [for (final (i, t) in of.indexed) if (t == null || at[i] != null) i];
    final short = [for (final i in out) at[i]];
    pairEdited(short, {for (final (i, t) in before.indexed) if (free.contains(t) && !t.gone && t.here != null) i}, before.length);
    for (final (n, i) in out.indexed) {
      if (of[i] == null && short[n] != null) free.remove(of[i] = before[short[n]!]);
    }
  }
  for (final (i, v) in now.indexed) {
    final t = of[i];
    if (t == null) {
      final id = _idOf(v);
      bool taken(String id) => switch (rows.all[id]) { null => false, final x => !free.contains(x) || x.here != null || (!x.gone && x.value != v) };
      var name = id;
      for (var n = 2; taken(name); n++) {
        name = '$id#$n';
      }
      final x = of[i] = rows.all[name] ??= _Thing(kind, name);
      free.remove(x);
      if (x.gone || x.value != v) x.say(v, stamp(x.when));
      x.saw(v, followed: true);
    } else if (v == t.value && !t.gone) {
      t.saw(v, followed: true);
    } else if (v != t.here || (adds && t.gone)) {
      t
        ..say(v, stamp(t.when))
        ..saw(v, followed: true);
    } else {
      t.saw(v, followed: false);
    }
  }
  final ids = [for (final t in of) t!.id];
  _noteMissing(rows, ids.toSet(), stamp, adds: adds);

  final all = [for (final t in rows.inOrder) t.id], here = jsonEncode(ids);
  if (order == null) {
    if (ids.isNotEmpty) rows.all[''] = _Thing(kind, '', here: here)..say(here, stamp(_Stamp.never));
    return;
  }
  if (!_same(ids, all) && here != order.here && !(adds && order.value != null)) {
    final mine = ids.toSet();
    final next = [...ids, ...all.where((id) => !mine.contains(id))];
    order
      ..say(jsonEncode(next), stamp(order.when))
      ..saw(here, followed: _same(ids, next));
  } else {
    order.saw(here, followed: _same(ids, all));
  }
}

/// All of each of [kinds] (true: a list) that something is waiting in, as it should be here.
Things _wantedThings(Database db, Map<String, bool> kinds) => {
      for (final MapEntry(key: kind, value: list) in kinds.entries)
        if (db.select('SELECT 1 FROM sync_things WHERE kind = ? AND NOT took LIMIT 1', [kind]).isNotEmpty)
          kind: switch (_ThingRows(db, kind)) {
            final rows when list => [for (final t in rows.inOrder) jsonDecode(t.value!)],
            final rows => {for (final t in rows.items) if (!t.gone) t.id: jsonDecode(t.value!)},
          },
    };

List<Waiting> _waitingThings(Database db, Set<String> kinds) => [
      for (final kind in kinds)
        for (final r in db.select('SELECT id, value, gone FROM sync_things WHERE kind = ? AND NOT took ORDER BY id', [kind]))
          (kind: kind, id: r['id'] as String, value: r['gone'] == 1 ? null : jsonDecode(r['value'] as String)),
    ];

/// This device has followed [a]'s thing as far as it does, if it's still what the others say.
void _followedThing(Database db, ({Waiting was, Object? here}) a) {
  final (:was, :here) = a;
  final r = db.select('SELECT * FROM sync_things WHERE kind = ? AND id = ?', [was.kind, was.id]).firstOrNull;
  if (r == null) return;
  final t = _Thing.of(r), said = t.gone ? null : t.value;
  db.execute('UPDATE sync_things SET here = ?, took = ? WHERE kind = ? AND id = ?',
      [here == null ? null : jsonEncode(here), said == (was.value == null ? null : jsonEncode(was.value)) ? 1 : 0, was.kind, was.id]);
}

/// It stays here, and comes back on the others.
void _keepThing(Database db, ({String kind, String id}) a) {
  final rows = _ThingRows(db, a.kind), t = rows.all[a.id];
  if (t == null || !t.gone || t.here == null) return;
  t
    ..say(t.here, _nowOn(db, t.when))
    ..saw(t.here, followed: true);
  t.took = true;
  rows.write();
}

List<Map<String, Object?>> _thingsSince(Database db, int since) => [
      for (final r in db.select("SELECT * FROM sync_things WHERE seq > ? AND kind != '' ORDER BY seq", [since]))
        {'kind': r['kind'], 'id': r['id'], 'at': r['at'], 'by': r['by'], if (r['gone'] == 0) 'value': jsonDecode(r['value'] as String)},
    ];

/// Another device's, checked: what can't be right in a kind known here is refused with the rest.
_Thing _readThing(Map t, _Stamp Function(Object?, Object?) stamp) {
  final kind = t['kind'] as String, id = t['id'] as String, value = t['value'];
  if (kind.isEmpty) throw const FormatException('A thing of no kind');
  final fine = switch (kind) {
    _ when value == null => true,
    'rules' || 'tabs' || 'savedSearches' || 'catalogue.tabs' => id.isEmpty ? value is List && value.every((x) => x is String) : value is Map,
    'repos' || 'extensions' => value is Map,
    'bl.adultTags' => value is String,
    _ => true,
  };
  if (!fine) throw const FormatException('Not what a thing of its kind is');
  return _Thing(kind, id, value: value == null ? null : jsonEncode(value), gone: value == null, when: stamp(t['at'], t['by']));
}

/// What becomes of [theirs]; [write] does it.
class _TakingThings {
  _TakingThings(this.db, this.job, List<_Thing> theirs) {
    final off = {for (final r in db.select("SELECT id FROM sync_things WHERE kind = '' AND here = 'off'")) r['id'] as String};
    for (final t in theirs) {
      final rows = _rows[t.kind] ??= _ThingRows(db, t.kind), s = rows.all[t.id];
      if (s == null) {
        rows.all[t.id] = _Thing(t.kind, t.id)..say(t.value, t.when)..took = t.gone;
        continue;
      }
      final newer = t.when > s.when;
      if (job.joining && t.id.isNotEmpty && s.here != null && !s.gone) {
        final both = t.gone ? s.value : _mergedText(s.value!, t.value!);
        if (both == s.value && !newer) continue;
        both == t.value ? s.say(both, newer ? t.when : _nowOn(db, s.when)) : s.say(both, _nowOn(db, newer ? t.when : s.when));
      } else if (newer || (job.joining && t.id.isEmpty && !t.gone)) {
        if (t.gone && !s.gone && s.here != null && !off.contains(t.kind)) {
          (_gone[t.kind] ??= []).add(s);
          if (job.keep) {
            s.say(s.here, _nowOn(db, t.when));
            continue;
          }
        }
        s.say(t.value, newer ? t.when : _nowOn(db, s.when));
      } else {
        continue;
      }
      s.took = t.id.isNotEmpty && (s.gone ? s.here == null : s.here == s.value);
    }
  }

  final Database db;
  final _Job job;
  final _rows = <String, _ThingRows>{}, _gone = <String, List<_Thing>>{};

  int removed(String kind) => _gone[kind]?.length ?? 0;
  bool get many => ['rules', 'extensions'].any((k) => removed(k) > _many && removed(k) * 4 > _rows[k]!.items.where((t) => t.here != null).length);

  void write() {
    for (final r in _rows.values) {
      r.write();
    }
  }
}
