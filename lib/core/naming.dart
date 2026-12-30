import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'models.dart';

const _reserved = {
  'con', 'prn', 'aux', 'nul', 'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7',
  'com8', 'com9', 'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9'
};

/// Valid as one path segment on every supported OS, and not hidden by a leading dot unless [dot].
String safeSegment(String s, {int maxBytes = 180, bool dot = false}) {
  s = s
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  // Trim by bytes: titles are often Japanese (3 bytes per character).
  while (utf8.encode(s).length > maxBytes) {
    s = String.fromCharCodes(s.runes.toList()..removeLast());
  }
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) return '_';
  if (!dot && s.startsWith('.')) s = '_${s.substring(1)}';
  if (_reserved.contains(s.split('.').first.toLowerCase())) return '_$s';
  return s;
}

/// `/` in the template makes subfolders; `/` inside a value never does.
List<String> expandFolder(String template, Gallery g) {
  String first(String ns, String d) => g.tagsIn(ns).firstOrNull ?? d;
  final vars = {
    'source': g.source,
    'id': g.shortId,
    'title': g.title,
    'title_alt': g.titleAlt.isEmpty ? g.title : g.titleAlt,
    'artist': first('artist', 'Unknown artist'),
    'group': first('group', 'No group'),
    'parody': first('parody', 'original'),
    'language': g.language.isEmpty ? 'unknown' : g.language,
    'category': g.category.isEmpty ? first('category', 'unknown') : g.category,
    'uploader': g.uploader.isEmpty ? 'unknown' : g.uploader,
    'pages': '${g.pages}',
    'date': g.posted?.toIso8601String().substring(0, 10) ?? 'unknown',
  };
  final segs = [
    for (final raw in template.split('/'))
      if (raw.trim().isNotEmpty) _segment(raw, vars, const {'id'})
  ];
  return segs.isEmpty ? [safeSegment('${g.source} ${g.shortId}')] : segs;
}

/// [raw] with its variables filled in. When too long, what is in [keep] is shortened last, so two
/// titles, chapters or pages never end up with one name: first the other values, then the words
/// typed in the template.
String _segment(String raw, Map<String, String> vars, Set<String> keep, {int maxBytes = 180}) {
  final parts = <(String?, String)>[];
  var at = 0;
  for (final m in RegExp(r'\{(\w+)\}').allMatches(raw)) {
    final v = vars[m[1]];
    if (v == null) continue;
    parts
      ..add((null, raw.substring(at, m.start)))
      ..add((m[1], v.replaceAll('/', '_')));
    at = m.end;
  }
  parts.add((null, raw.substring(at)));

  int bytes(String s) => utf8.encode(s).length;
  var over = parts.fold(0, (n, x) => n + bytes(x.$2)) - maxBytes;
  for (final may in <bool Function(String?)>[(k) => k != null && !keep.contains(k), (k) => k == null]) {
    while (over > 0) {
      var longest = -1;
      for (final (i, (k, v)) in parts.indexed) {
        if (may(k) && v.runes.length > 1 && (longest < 0 || v.length > parts[longest].$2.length)) longest = i;
      }
      if (longest < 0) break;
      final (k, v) = parts[longest];
      final runes = v.runes.toList(), last = runes.removeLast();
      parts[longest] = (k, String.fromCharCodes(runes));
      over -= bytes(String.fromCharCode(last));
    }
  }
  if (over > 0) {
    // Even those are too long: cut, but still told apart.
    for (final (i, (k, v)) in parts.indexed) {
      if (keep.contains(k) && v.length > 40) parts[i] = (k, '${String.fromCharCodes(v.runes.take(8))}~${sha1.convert(utf8.encode(v)).toString().substring(0, 12)}');
    }
  }
  return safeSegment([for (final (_, v) in parts) v].join(), maxBytes: maxBytes, dot: raw.trimLeft().startsWith('.'));
}

/// [index] numbers chapters the source gave no number. [withId] tells it from another with the
/// same number and title.
String expandChapter(String template, Gallery chapter, int index, {bool withId = false}) {
  final n = chapter.chapterNumber;
  final whole = n == null ? '${index + 1}' : '${n.truncate()}';
  final number = whole.padLeft(3, '0') + (n == null || n == n.truncateToDouble() ? '' : '$n'.substring('$n'.indexOf('.')));
  final t = (template.trim().isEmpty ? '{number} {chapter}' : template).replaceAll('/', '_');
  return _segment(withId ? '$t{apart}' : t, {'number': number, 'chapter': chapter.chapterTitle, 'id': chapter.chapter, 'apart': ' [${chapter.chapter}]'},
      const {'number', 'id', 'apart'});
}

/// {page} is always there so a gallery's files can't overwrite each other.
String expandFile(String template, Gallery g, int index) {
  final w = '${g.pages}'.length.clamp(3, 6);
  final t = (template.contains('{page}') ? template : '$template{page}').replaceAll('/', '_');
  return _segment(t, {'page': '${index + 1}'.padLeft(w, '0'), 'id': g.shortId, 'title': g.title}, const {'page', 'id'}, maxBytes: 200);
}

/// A page saved on its own: title, chapter and page number, and what kind of picture it is.
String pageFileName(Gallery g, int index, List<int> bytes) {
  final ext = imageExt(bytes, ''), w = '${g.pages}'.length.clamp(3, 6);
  final name = _segment(g.chapter.isEmpty ? '{title} - {page}' : '{title} - {chapter} - {page}',
      {'title': g.title, 'chapter': g.chapterTitle, 'page': '${index + 1}'.padLeft(w, '0')}, const {'page'});
  return ext.isEmpty ? name : '$name.$ext';
}

String imageExt(List<int> b, String url) {
  bool at(int o, List<int> sig) {
    if (b.length < o + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (b[o + i] != sig[i]) return false;
    }
    return true;
  }

  if (at(0, [0xFF, 0xD8])) return 'jpg';
  if (at(0, [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (at(0, [0x47, 0x49, 0x46])) return 'gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) return 'webp';
  if (at(4, [0x66, 0x74, 0x79, 0x70, 0x61, 0x76, 0x69])) return 'avif';
  return '';
}
