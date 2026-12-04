import 'dart:convert';

import 'models.dart';

const _reserved = {
  'con', 'prn', 'aux', 'nul', 'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7',
  'com8', 'com9', 'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9'
};

/// Makes one path segment valid on every supported OS.
String safeSegment(String s, {int maxBytes = 180}) {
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
  if (_reserved.contains(s.split('.').first.toLowerCase())) return '_$s';
  return s;
}

/// Expands a user template. `/` in the template makes subfolders; `/` inside
/// a value never does.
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
      if (raw.trim().isNotEmpty) _segment(raw, vars)
  ];
  return segs.isEmpty ? [safeSegment('${g.source} ${g.shortId}')] : segs;
}

/// Expands one segment. When it is too long and ends in an id, the title part
/// is shortened instead, so two galleries never collapse into one folder.
String _segment(String raw, Map<String, String> vars) {
  String expand(Map<String, String> v) => raw.replaceAllMapped(
      RegExp(r'\{(\w+)\}'), (m) => v[m.group(1)]?.replaceAll('/', '_') ?? m.group(0)!);
  var v = vars;
  while (utf8.encode(expand(v)).length > 180) {
    String? longest;
    for (final k in v.keys) {
      if (k == 'id' || !raw.contains('{$k}')) continue;
      if (longest == null || v[k]!.length > v[longest]!.length) longest = k;
    }
    if (longest == null || v[longest]!.length < 2) break;
    final r = v[longest]!.runes.toList()..removeLast();
    v = {...v, longest: String.fromCharCodes(r)};
  }
  return safeSegment(expand(v));
}

/// A chapter's folder inside its series folder. [index] numbers chapters the source gave no
/// number.
String expandChapter(String template, Gallery chapter, int index) {
  final n = chapter.chapterNumber;
  final whole = n == null ? '${index + 1}' : '${n.truncate()}';
  final number = whole.padLeft(3, '0') + (n == null || n == n.truncateToDouble() ? '' : '$n'.substring('$n'.indexOf('.')));
  final out = (template.trim().isEmpty ? '{number} {chapter}' : template)
      .replaceAll('{number}', number)
      .replaceAll('{chapter}', chapter.chapterTitle.replaceAll('/', '_'))
      .replaceAll('{id}', chapter.chapter.replaceAll('/', '_'));
  return safeSegment(out);
}

/// {page} is always present so files of one gallery cannot overwrite each other.
String expandFile(String template, Gallery g, int index) {
  final w = '${g.pages}'.length.clamp(3, 6);
  final t = template.contains('{page}') ? template : '$template{page}';
  return safeSegment(t
      .replaceAll('{page}', '${index + 1}'.padLeft(w, '0'))
      .replaceAll('{id}', g.shortId)
      .replaceAll('{title}', g.title), maxBytes: 200);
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
