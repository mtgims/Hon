import 'models.dart';
import 'query.dart';
import 'l10n.dart';

/// Rules only come from the user. Nothing in the app adds one or filters on its own.
enum BlAction { hide, blur, dim, allow }

enum BlField {
  tag, title, uploader, category, language, artist, group, parody, character,
  pages, rating, favorites, id
}

enum BlMatch { exact, contains, wildcard, regex }

const numericFields = {BlField.pages, BlField.rating, BlField.favorites};

class BlRule {
  String list;
  BlField field;
  BlMatch match;
  String pattern;
  BlAction action;
  Set<String> sources; // empty = every source
  bool enabled, caseSensitive;

  BlRule({
    this.list = 'Default',
    this.field = BlField.tag,
    this.match = BlMatch.exact,
    this.pattern = '',
    this.action = BlAction.hide,
    Set<String>? sources,
    this.enabled = true,
    this.caseSensitive = false,
  }) : sources = sources ?? {};

  Map<String, dynamic> toJson() => {
        'list': list,
        'field': field.name,
        'match': match.name,
        'pattern': pattern,
        'action': action.name,
        'sources': sources.toList(),
        'enabled': enabled,
        'caseSensitive': caseSensitive,
      };

  static T _by<T extends Enum>(List<T> v, Object? n, T d) =>
      v.firstWhere((e) => e.name == n, orElse: () => d);

  factory BlRule.fromJson(Map j) => BlRule(
        list: j['list'] as String? ?? 'Default',
        field: _by(BlField.values, j['field'], BlField.tag),
        match: _by(BlMatch.values, j['match'], BlMatch.exact),
        pattern: j['pattern'] as String? ?? '',
        action: _by(BlAction.values, j['action'], BlAction.hide),
        sources: (j['sources'] as List? ?? []).cast<String>().toSet(),
        enabled: j['enabled'] != false,
        caseSensitive: j['caseSensitive'] == true,
      );

  BlRule copy() => BlRule.fromJson(toJson());

  /// Null when valid, otherwise a message for the editor.
  String? get problem {
    if (pattern.trim().isEmpty) return tr('Pattern is empty');
    if (numericFields.contains(field)) {
      return compareNum(0, pattern) == null
          ? tr('Use a number with an optional operator, e.g. <5 or >=200')
          : null;
    }
    if (match == BlMatch.regex) {
      try {
        RegExp(pattern);
      } on FormatException catch (e) {
        return tr('Invalid regex: {error}', {'error': e.message});
      }
    }
    return null;
  }

  bool Function(String)? _test;
  String? _testKey;

  bool Function(String) _matcher() {
    final key = '${match.name}|$caseSensitive|$pattern';
    if (_testKey == key) return _test!;
    _testKey = key;
    String norm(String s) => caseSensitive ? s : s.toLowerCase();
    final p = norm(pattern.trim());
    switch (match) {
      case BlMatch.exact:
        _test = (s) => norm(s) == p;
      case BlMatch.contains:
        _test = (s) => norm(s).contains(p);
      case BlMatch.wildcard:
        final re = RegExp(
            '^${RegExp.escape(pattern.trim()).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
            caseSensitive: caseSensitive);
        _test = re.hasMatch;
      case BlMatch.regex:
        final re = RegExp(pattern, caseSensitive: caseSensitive);
        _test = re.hasMatch;
    }
    return _test!;
  }

  bool matches(Gallery g) {
    if (!enabled || problem != null) return false;
    if (sources.isNotEmpty && !sources.contains(g.source)) return false;
    if (numericFields.contains(field)) {
      final num v = switch (field) {
        BlField.pages => g.pages,
        BlField.rating => g.rating,
        _ => g.favorites,
      };
      return compareNum(v, pattern) ?? false;
    }
    final t = _matcher();
    return switch (field) {
      BlField.tag => g.tags.any((x) => t(x.name) || t(x.key)),
      BlField.title => t(g.title) || (g.titleAlt.isNotEmpty && t(g.titleAlt)),
      BlField.uploader => g.uploader.isNotEmpty && t(g.uploader),
      BlField.category => (g.category.isNotEmpty && t(g.category)) ||
          g.tagsIn('category').any(t),
      BlField.language => g.tagsIn('language').any(t),
      BlField.artist => g.tagsIn('artist').any(t),
      BlField.group => g.tagsIn('group').any(t),
      BlField.parody => g.tagsIn('parody').any(t),
      BlField.character => g.tagsIn('character').any(t),
      BlField.id => t(g.id) || t(g.shortId),
      _ => false,
    };
  }
}

class Verdict {
  final BlAction? action; // null = show normally
  final BlRule? rule;
  const Verdict([this.action, this.rule]);
}

/// Precedence: allow > hide > blur > dim.
Verdict judge(Gallery g, List<BlRule> rules, [Set<String> disabledLists = const {}]) {
  BlRule? worst;
  for (final r in rules) {
    if (disabledLists.contains(r.list) || !r.matches(g)) continue;
    if (r.action == BlAction.allow) return Verdict(null, r);
    if (worst == null || r.action.index < worst.action.index) worst = r;
  }
  return Verdict(worst?.action, worst);
}

/// One pattern per line, `#` comments. Prefixes: `!` allow, `~` blur, `?` dim; `field=pattern`;
/// `/regex/`; `*` wildcard.
List<BlRule> parseBlacklistText(String text, {String list = 'Imported'}) {
  final out = <BlRule>[];
  for (var line in text.split('\n')) {
    line = line.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    var action = BlAction.hide;
    final a = {'!': BlAction.allow, '~': BlAction.blur, '?': BlAction.dim}[line[0]];
    if (a != null) {
      action = a;
      line = line.substring(1).trim();
    }
    var field = BlField.tag;
    final eq = line.indexOf('=');
    if (eq > 0) {
      for (final f in BlField.values) {
        if (f.name == line.substring(0, eq).trim().toLowerCase()) {
          field = f;
          line = line.substring(eq + 1).trim();
          break;
        }
      }
    }
    if (line.isEmpty) continue;
    var match = BlMatch.exact;
    if (line.length > 2 && line.startsWith('/') && line.endsWith('/')) {
      match = BlMatch.regex;
      line = line.substring(1, line.length - 1);
    } else if (line.contains('*')) {
      match = BlMatch.wildcard;
    } else if (field == BlField.title) {
      match = BlMatch.contains;
    }
    out.add(BlRule(
        list: list, field: field, match: match, pattern: line, action: action));
  }
  return out;
}
