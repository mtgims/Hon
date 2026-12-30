import 'dart:convert';

import 'models.dart';

/// What a `ComicInfo.xml` says of a comic (ComicRack's format, which most comic tools write).
class ComicInfo {
  final String series, title, summary, web, language;
  final double? number;
  final DateTime? date;
  final List<Tag> tags;

  /// Its pages go from right to left.
  final bool rightToLeft;
  const ComicInfo({this.series = '', this.title = '', this.summary = '', this.web = '', this.language = '', this.number, this.date, this.tags = const [], this.rightToLeft = false});

  static final _comment = RegExp(r'<!--.*?-->', dotAll: true);
  static final _cdata = RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true);
  // The format is flat: every field is an element of text right under the root.
  static final _field = RegExp(r'<([A-Za-z]+)(?:\s[^<>]*)?>([^<]*)</\1\s*>');
  static final _entity = RegExp(r'&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|(amp|lt|gt|quot|apos));');

  /// Null when it isn't one.
  static ComicInfo? parse(String xml) {
    if (!xml.contains('<ComicInfo')) return null;
    final flat = xml.replaceAll(_comment, '').replaceAllMapped(_cdata, (m) => const HtmlEscape(HtmlEscapeMode.element).convert(m[1]!));
    final f = {for (final m in _field.allMatches(flat)) m[1]!.toLowerCase(): _text(m[2]!)};
    String at(String k) => f[k] ?? '';
    final year = int.tryParse(at('year')), web = at('web').split(RegExp(r'[\s,]')).first;
    final tags = <String, Tag>{};
    void add(String ns, String field) {
      for (final name in at(field).split(RegExp(r'[,;\n]'))) {
        if (name.trim().isEmpty) continue;
        final t = Tag(ns, name.trim());
        tags.putIfAbsent(t.key.toLowerCase(), () => t);
      }
    }

    add('author', 'writer');
    for (final x in const ['penciller', 'inker', 'coverartist']) {
      add('artist', x);
    }
    add('group', 'translator');
    add('genre', 'genre');
    add('tag', 'tags');
    add('character', 'characters');
    final code = at('languageiso').toLowerCase();
    if (code.isNotEmpty) tags['language'] = Tag('language', _languages[code.split(RegExp('[-_]')).first] ?? code);
    return ComicInfo(
      series: at('series'),
      title: at('title'),
      summary: at('summary'),
      web: RegExp(r'^https?://').hasMatch(web) ? web : '',
      language: code,
      number: double.tryParse(at('number')),
      date: year == null || year < 1 || year > 9999 ? null : DateTime(year, _within(at('month'), 12), _within(at('day'), 31)),
      tags: tags.values.toList(),
      rightToLeft: at('manga').toLowerCase() == 'yesandrighttoleft',
    );
  }

  static int _within(String s, int max) => switch (int.tryParse(s)) { final n? when n >= 1 && n <= max => n, _ => 1 };

  static String _text(String s) => s.replaceAllMapped(_entity, (m) {
        final code = m[1] != null ? int.parse(m[1]!) : m[2] != null ? int.parse(m[2]!, radix: 16) : null;
        if (code != null) return code == 0 || code > 0x10FFFF || (code >= 0xD800 && code < 0xE000) ? '' : String.fromCharCode(code);
        return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"}[m[3]]!;
      }).trim();

  // Language tags are English names, as the sites' own tags have them.
  static const _languages = {
    'en': 'english', 'es': 'spanish', 'pt': 'portuguese', 'fr': 'french', 'de': 'german', 'it': 'italian', 'ru': 'russian',
    'ja': 'japanese', 'zh': 'chinese', 'ko': 'korean', 'pl': 'polish', 'tr': 'turkish', 'vi': 'vietnamese', 'th': 'thai',
    'id': 'indonesian', 'ar': 'arabic', 'nl': 'dutch', 'uk': 'ukrainian', 'cs': 'czech', 'hu': 'hungarian', 'ca': 'catalan',
  };
}
