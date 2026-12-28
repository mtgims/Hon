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
    return _texts(field, g).any(_matcher());
  }
}

/// What a rule on [field] is checked against.
List<String> _texts(BlField field, Gallery g) => switch (field) {
      BlField.tag => [for (final x in g.tags) ...[x.name, x.key]],
      BlField.title => [g.title, if (g.titleAlt.isNotEmpty) g.titleAlt],
      BlField.uploader => [if (g.uploader.isNotEmpty) g.uploader],
      BlField.category => [if (g.category.isNotEmpty) g.category, ...g.tagsIn('category')],
      BlField.language || BlField.artist || BlField.group || BlField.parody || BlField.character => g.tagsIn(field.name),
      BlField.id => [g.id, g.shortId],
      BlField.pages || BlField.rating || BlField.favorites => const [],
    };

class Verdict {
  final BlAction? action; // null = show normally
  final BlRule? rule;
  const Verdict([this.action, this.rule]);
}

/// Rules made ready once to judge many titles: thousands of rules cost about as much as a few.
/// Precedence: allow > hide > blur > dim, then the first in the list.
class RuleSet {
  final List<BlRule> _rules;
  final _numbers = <int>[];
  final _fields = <BlField, _FieldRules>{};

  RuleSet(Iterable<BlRule> rules, [Set<String> disabledLists = const {}])
      : _rules = [for (final r in rules) if (r.enabled && !disabledLists.contains(r.list) && r.problem == null) r] {
    for (final (i, r) in _rules.indexed) {
      numericFields.contains(r.field) ? _numbers.add(i) : (_fields[r.field] ??= _FieldRules()).add(i, r);
    }
  }

  Verdict judge(Gallery g) => _judge(g, _fields.keys, _numbers);

  /// By the rules on tags alone.
  Verdict judgeTag(Tag tag, String source) =>
      _judge(Gallery(source: source, id: '', title: '', tags: [tag]), [if (_fields.containsKey(BlField.tag)) BlField.tag], const []);

  Verdict _judge(Gallery g, Iterable<BlField> fields, List<int> numbers) {
    final first = <BlAction, int>{};
    void hit(int i) {
      final r = _rules[i];
      if (r.sources.isNotEmpty && !r.sources.contains(g.source)) return;
      if (i < (first[r.action] ?? _rules.length)) first[r.action] = i;
    }

    for (final f in fields) {
      for (final text in _texts(f, g)) {
        _fields[f]!.matching(text).forEach(hit);
      }
    }
    for (final i in numbers) {
      if (_rules[i].matches(g)) hit(i);
    }
    for (final a in const [BlAction.allow, BlAction.hide, BlAction.blur, BlAction.dim]) {
      if (first[a] case final i?) return Verdict(a == BlAction.allow ? null : a, _rules[i]);
    }
    return const Verdict();
  }
}

/// The rules on one field, by their place in the list.
class _FieldRules {
  final _exact = <String, List<int>>{}, _exactCase = <String, List<int>>{};
  final _contains = <(int, String)>[], _containsCase = <(int, String)>[];
  final _patterns = <(int, String, bool Function(String))>[];

  /// Titles share their tags, and are judged again each time they're drawn.
  final _known = <String, List<int>>{};
  static const _keep = 20000;

  void add(int i, BlRule r) {
    final text = r.pattern.trim(), p = r.caseSensitive ? text : text.toLowerCase();
    switch (r.match) {
      case BlMatch.exact:
        ((r.caseSensitive ? _exactCase : _exact)[p] ??= []).add(i);
      case BlMatch.contains:
        (r.caseSensitive ? _containsCase : _contains).add((i, p));
      case BlMatch.wildcard:
        _patterns.add((i, _within(text), r._matcher()));
      case BlMatch.regex:
        _patterns.add((i, '', r._matcher()));
    }
  }

  /// The longest text a match of the wildcard has in it, lowercase, to rule most out before its
  /// slower RegExp. Only ASCII: beyond it, toLowerCase and RegExp disagree on what's the same letter.
  static String _within(String wildcard) => wildcard
      .split(RegExp(r'[*?]'))
      .where((x) => x.codeUnits.every((c) => c < 128))
      .fold('', (a, b) => b.length > a.length ? b : a)
      .toLowerCase();

  List<int> matching(String text) {
    if (_known[text] case final l?) return l;
    if (_known.length >= _keep) _known.clear();
    final lower = text.toLowerCase();
    return _known[text] = [
      ...?_exact[lower],
      ...?_exactCase[text],
      for (final (i, p) in _contains) if (lower.contains(p)) i,
      for (final (i, p) in _containsCase) if (text.contains(p)) i,
      for (final (i, part, test) in _patterns) if (lower.contains(part) && test(text)) i,
    ];
  }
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
