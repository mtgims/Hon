import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'l10n.dart';
import 'models.dart';

/// The source id Hon gives titles of Mihon's source [id]. No extension can have it: theirs have
/// no slash.
String mihonSource(Object id) => '$mihonPrefix$id';
const mihonPrefix = 'mihon/';

/// A chapter as the backup has it. [at] null: it was read, or left at [page], without a date.
class MihonReading {
  final Chapter chapter;
  final bool read;
  final int page;
  final DateTime? at;
  const MihonReading(this.chapter, {required this.read, required this.page, this.at});
}

class MihonTitle {
  /// With its chapters, in reading order.
  final Gallery gallery;

  /// In Mihon's library, and not only read there.
  final bool favorite;
  final DateTime? added;

  /// Names of its categories.
  final List<String> categories;
  final List<MihonReading> readings;
  const MihonTitle(this.gallery, {required this.favorite, required this.added, required this.categories, required this.readings});
}

/// A Mihon backup (`.tachibk`, or a fork's of the same format), read whole or not at all.
class MihonBackup {
  final List<MihonTitle> titles;

  /// In the user's order.
  final List<String> categories;

  /// Hon's id for each of its sources ([mihonSource]) → its name.
  final Map<String, String> sources;
  const MihonBackup(this.titles, this.categories, this.sources);

  /// The largest file read, and what it may unpack to.
  static const maxBytes = 128 << 20, maxUnpacked = 512 << 20;

  /// Throws a [FormatException] that says why when [file] isn't a whole backup.
  factory MihonBackup.read(Uint8List file, {int maxUnpacked = maxUnpacked}) {
    if (file.length < 2) throw FormatException(tr("It isn't a Mihon backup"));
    final gzipped = file[0] == 0x1f && file[1] == 0x8b;
    if (!gzipped && file[0] == 0x7b) throw FormatException(tr('It was made by a very old version of the app. Make a new backup there'));
    try {
      return _backup(gzipped ? _unpack(file, maxUnpacked) : file);
    } on _Broken {
      throw FormatException(gzipped ? tr('The backup is damaged or incomplete') : tr("It isn't a Mihon backup"));
    }
  }
}

class _Broken implements Exception {
  const _Broken();
}

Uint8List _unpack(Uint8List file, int max) {
  final out = BytesBuilder(copy: false);
  final into = gzip.decoder.startChunkedConversion(_Capped(out, max));
  try {
    const step = 1 << 16;
    for (var i = 0; i < file.length; i += step) {
      into.add(Uint8List.sublistView(file, i, i + step > file.length ? file.length : i + step));
    }
    into.close();
  } on FormatException {
    throw const _Broken();
  }
  // The decoder says nothing of a file that ends early; gzip's last four bytes are its length.
  if (file.length < 18 || ByteData.sublistView(file).getUint32(file.length - 4, Endian.little) != out.length & 0xffffffff) throw const _Broken();
  return out.takeBytes();
}

class _Capped implements Sink<List<int>> {
  final BytesBuilder out;
  final int max;
  _Capped(this.out, this.max);
  @override
  void add(List<int> data) {
    if (out.length + data.length > max) throw const _Broken();
    out.add(data);
  }

  @override
  void close() {}
}

/// Protocol Buffers' wire format: fields as (number, wire type, value), those not asked for skipped.
class _Fields {
  final Uint8List bytes;
  final ByteData _data;
  int _at = 0;
  _Fields(this.bytes) : _data = ByteData.sublistView(bytes);

  int field = 0;
  int _type = 0;

  bool next() {
    if (_at == bytes.length) return false;
    final tag = _varint();
    field = tag >>> 3;
    _type = tag & 7;
    if (field == 0) throw const _Broken();
    return true;
  }

  int _varint() {
    var v = 0;
    for (var shift = 0; shift < 70; shift += 7) {
      if (_at >= bytes.length) throw const _Broken();
      final b = bytes[_at++];
      if (shift < 64) v |= (b & 0x7f) << shift;
      if (b < 0x80) return v;
    }
    throw const _Broken();
  }

  int _take(int n) {
    if (n < 0 || n > bytes.length - _at) throw const _Broken();
    final from = _at;
    _at += n;
    return from;
  }

  void _want(int type) {
    if (_type != type) throw const _Broken();
  }

  void skip() {
    switch (_type) {
      case 0:
        _varint();
      case 1:
        _take(8);
      case 2:
        _take(_varint());
      case 5:
        _take(4);
      default:
        throw const _Broken();
    }
  }

  int integer() {
    _want(0);
    return _varint();
  }

  /// A list of integers comes one by one or packed in one field.
  void integers(List<int> into) {
    if (_type == 0) return into.add(_varint());
    final l = message();
    while (l._at < l.bytes.length) {
      into.add(l._varint());
    }
  }

  double float() {
    _want(5);
    return _data.getFloat32(_take(4), Endian.little);
  }

  _Fields message() {
    _want(2);
    final n = _varint(), from = _take(n);
    return _Fields(Uint8List.sublistView(bytes, from, from + n));
  }

  String text() => utf8.decode(message().bytes, allowMalformed: true);
}

DateTime? _time(int ms) => ms <= 0 || ms > 8640000000000000 ? null : DateTime.fromMillisecondsSinceEpoch(ms);

/// Ids are Mihon's addresses; `#` ends a series' key, so it's written as an address would.
String _id(String url) => url.replaceAll('%', '%25').replaceAll('#', '%23');

/// The address an id was made from.
String mihonUrl(String id) => id.replaceAll('%23', '#').replaceAll('%25', '%');

String _language(String l) => switch (l.toLowerCase()) { 'all' || 'other' || 'multi' => '', final x => x };

MihonBackup _backup(Uint8List bytes) {
  final f = _Fields(bytes);
  final raw = <_Title>[], order = <int, String>{}, names = <int, String>{}, languages = <int, String>{};
  while (f.next()) {
    switch (f.field) {
      case 1:
        raw.add(_Title(f.message()));
      case 2:
        final c = f.message();
        var name = '', at = 0;
        while (c.next()) {
          switch (c.field) {
            case 1:
              name = c.text();
            case 2:
              at = c.integer();
            default:
              c.skip();
          }
        }
        if (name.trim().isNotEmpty) order[at] = name.trim();
      case 101:
        final s = f.message();
        var name = '', id = 0, language = '';
        while (s.next()) {
          switch (s.field) {
            case 1:
              name = s.text();
            case 2:
              id = s.integer();
            case 3:
              language = s.text();
            default:
              s.skip();
          }
        }
        // Mihon writes the number for a source it had no name for.
        if (name.trim().isNotEmpty && name != '$id') names[id] = name.trim();
        languages[id] = _language(language);
      default:
        f.skip();
    }
  }
  if (raw.isEmpty && order.isEmpty) throw FormatException(tr('The backup has no titles'));
  return MihonBackup(
    [for (final t in raw) t.made(order, languages[t.source] ?? '')],
    [for (final k in order.keys.toList()..sort()) order[k]!],
    {for (final t in raw) mihonSource(t.source): names[t.source] ?? '${t.source}'},
  );
}

class _Title {
  int source = 0, status = 0;
  int? added;
  var url = '', title = '', artist = '', author = '', description = '', thumb = '', language = '';
  final genres = <String>[], others = <String>[], categories = <int>[], chapters = <_Chapter>[];
  final history = <String, int>{};
  var favorite = true;

  _Title(_Fields f) {
    var has = false;
    while (f.next()) {
      switch (f.field) {
        case 1:
          source = f.integer();
          has = true;
        case 2:
          url = f.text();
        case 3:
          title = f.text().trim();
        case 4:
          artist = f.text().trim();
        case 5:
          author = f.text().trim();
        case 6:
          description = f.text();
        case 7:
          genres.add(f.text().trim());
        case 8:
          status = f.integer();
        case 9:
          thumb = f.text();
        case 13:
          added = f.integer();
        case 16:
          chapters.add(_Chapter(f.message()));
        case 17:
          f.integers(categories);
        case 100:
          favorite = f.integer() != 0;
        case 104:
          final h = f.message();
          var url = '', at = 0;
          while (h.next()) {
            switch (h.field) {
              case 1:
                url = h.text();
              case 2:
                at = h.integer();
              default:
                h.skip();
            }
          }
          if (at > (history[url] ?? 0)) history[url] = at;
        case 114:
          others.add(f.text().trim());
        case 116:
          language = _language(f.text());
        default:
          f.skip();
      }
    }
    if (url.isEmpty) url = title;
    if (!has || url.isEmpty) throw const _Broken();
  }

  static const _statuses = {1: 'ongoing', 2: 'completed', 3: 'licensed', 4: 'completed', 5: 'cancelled', 6: 'hiatus'};

  MihonTitle made(Map<int, String> order, String sourceLanguage) {
    // Mihon counts from the top of the site's list, which has the newest first.
    final indexed = chapters.indexed.toList()
      ..sort((a, b) => b.$2.order == a.$2.order ? a.$1.compareTo(b.$1) : b.$2.order.compareTo(a.$2.order));
    final spoken = language.isEmpty ? sourceLanguage : language;
    final list = <Chapter>[], readings = <MihonReading>[], ids = <String>{};
    for (final (_, c) in indexed) {
      if (!ids.add(c.url)) continue;
      final made = c.made(spoken);
      list.add(made);
      final at = _time(history[c.url] ?? 0);
      if (c.read || c.page > 0 || at != null) readings.add(MihonReading(made, read: c.read, page: c.page, at: at));
    }
    List<String> people(String s) => [for (final x in s.split(',')) if (x.trim().isNotEmpty) x.trim()];
    return MihonTitle(
      Gallery(
        source: mihonSource(source),
        id: _id(url),
        title: title.isEmpty ? url : title,
        titleAlt: others.where((o) => o.isNotEmpty && o != title).firstOrNull ?? '',
        thumb: thumb.startsWith('https://') || thumb.startsWith('http://') ? thumb : '',
        description: description,
        kind: 'series',
        tags: {
          for (final a in people(author)) Tag('author', a),
          for (final a in people(artist)) Tag('artist', a),
          for (final g in genres) if (g.isNotEmpty) Tag('genre', g),
          if (_statuses[status] case final s?) Tag('status', s),
        }.toList(),
        chapters: list,
      ),
      favorite: favorite,
      added: _time(added ?? 0),
      categories: {for (final c in categories) ?order[c]}.toList(),
      readings: readings,
    );
  }
}

class _Chapter {
  var url = '', name = '', group = '', text = '', language = '';
  final groups = <String>[];
  var read = false;
  int page = 0, posted = 0, order = 0;
  // Kotlin leaves a field at its default out of the file: no number is chapter 0, and -1 none.
  double number = 0;

  _Chapter(_Fields f) {
    while (f.next()) {
      switch (f.field) {
        case 1:
          url = f.text();
        case 2:
          name = f.text().trim();
        case 3:
          group = f.text().trim();
        case 4:
          read = f.integer() != 0;
        case 6:
          page = f.integer().clamp(0, 1 << 30);
        case 8:
          posted = f.integer();
        case 9:
          number = f.float();
        case 10:
          order = f.integer();
        case 15:
          text = f.text();
        case 16:
          groups.add(f.text().trim());
        case 17:
          language = _language(f.text());
        default:
          f.skip();
      }
    }
    if (url.isEmpty) url = name.isEmpty ? '$number' : name;
  }

  /// A 32-bit 10.1 is 10.1000003: no other source's 10.1 equals that.
  double? get _number => switch (double.tryParse(text)) {
        final n? when n.isFinite && n >= 0 => n,
        _ => number.isFinite && number >= 0 ? double.parse(number.toStringAsFixed(3)) : null,
      };

  Chapter made(String spoken) => Chapter(
        id: _id(url),
        title: name,
        number: _number,
        posted: _time(posted),
        language: language.isEmpty ? spoken : language,
        groups: [for (final g in groups.isEmpty ? [group] : groups) if (g.isNotEmpty) g],
      );
}
