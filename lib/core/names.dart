import 'models.dart';
import 'versions.dart';

/// The names one title goes by, gathered from its copies as they are found: which to ask a
/// source for next, and whether a result is that title.
///
/// A source is asked once per language: one asked in English for a title it doesn't have
/// rarely lists it under another English name, while a site in Spanish may only know its
/// Spanish one.
class NameList {
  /// [lang]: the language of [seed]'s main title, when its source has only one.
  NameList(Gallery seed, {String lang = ''}) : _edition = CopyFacts(seed).kind {
    learn(seed, lang: lang, seed: true);
  }

  final String _edition;
  final _names = <_Name>[];
  final _byKey = <String, _Name>{};

  /// Every name so far, in the order they were found.
  List<String> get all => [for (final n in _names) n.title];

  /// Every name's [titleKey], in the same order.
  List<String> get keys => [for (final n in _names) n.key];

  /// Adds [g]'s names: its main title, every other it lists with their languages, and the
  /// alternative one shown. [lang] is the language of its main title when its source has only
  /// one. The first title's own names may be asked for whatever their language; a copy's only
  /// when their language is known, since a copy's unmarked names are often another work's.
  void learn(Gallery g, {String lang = '', bool seed = false}) {
    void add(String title, String lang, {bool main = false}) {
      final k = titleKey(title);
      if (k.length < 3) return;
      final kind = main && _names.isEmpty ? _main : _kind(lang);
      final n = _byKey[k] ??= _Name(title.trim(), k);
      if (n.kinds.isEmpty) _names.add(n);
      // A copy's name of unknown language says nothing about one already known.
      if (seed || kind.isNotEmpty || n.kinds.isEmpty) n.kinds.add(kind);
      if (main && lang.isNotEmpty) n.kinds.add(_kind(lang));
      n.askable = n.askable || seed || kind.isNotEmpty;
    }

    add(g.title, lang, main: true);
    for (final n in g.names) {
      add(n.title, n.lang);
    }
    for (final t in g.titleAlt.split(altSeparators)) {
      add(t, '');
    }
  }

  /// Whether [g] is this title: one of its names is one of these, and it is the same kind of
  /// edition.
  bool matches(Gallery g) => matchesFacts(CopyFacts(g));

  /// [matches], from a copy's facts.
  bool matchesFacts(CopyFacts f) => f.kind == _edition && f.names.keys.any(_byKey.containsKey);

  /// The next name to search a source in [languages] for, after the names whose keys are in
  /// [asked]; null when none is worth a search there, or [most] were asked. The first title first; then a name in a
  /// language the source wasn't asked in yet: its own languages, the romanized original,
  /// English, an unmarked one; any other language only for a source that names none. A name in
  /// a script the source doesn't use is never asked: a Korean name finds nothing on a site in
  /// Spanish.
  String? next(List<String> languages, Set<String> asked, {int? most}) {
    if (most != null && asked.length >= most) return null;
    final langs = {for (final l in languages) baseLanguage(l)};
    final scripts = scriptsFor(langs);
    final tried = {for (final k in asked) ...?_byKey[k]?.kinds};
    int? rank(String kind) => tried.contains(kind)
        ? null
        : kind == _main
            ? -1
            : langs.contains(kind)
                ? 0
                : switch (kind) { _romanized => 1, 'en' => 2, '' => 3, _ => langs.isEmpty ? 4 : null };
    _Name? best;
    int? bestRank;
    for (final n in _names) {
      if (!n.askable || asked.contains(n.key) || !scripts.contains(n.script)) continue;
      final r = [for (final k in n.kinds) ?rank(k)].fold<int?>(null, (a, b) => a == null || b < a ? b : a);
      if (r != null && (bestRank == null || r < bestRank)) (best, bestRank) = (n, r);
    }
    return best?.title;
  }
}

const _main = 'main', _romanized = 'ro';

/// What a name counts as when choosing which to ask for: its base language, [_romanized] for a
/// romanized original (`ko-ro`, `ja-ro`), empty when the source didn't say.
String _kind(String lang) => lang.endsWith('-ro') ? _romanized : baseLanguage(lang);

class _Name {
  _Name(this.title, this.key);
  final String title, key;
  late final script = scriptOf(title);
  final kinds = <String>{};
  bool askable = false;
}

final _hangul = RegExp(r'\p{Script=Hangul}', unicode: true);
final _kana = RegExp(r'[\p{Script=Hiragana}\p{Script=Katakana}]', unicode: true);
final _han = RegExp(r'\p{Script=Han}', unicode: true);
final _cyrillic = RegExp(r'\p{Script=Cyrillic}', unicode: true);
final _thai = RegExp(r'\p{Script=Thai}', unicode: true);
final _arabic = RegExp(r'\p{Script=Arabic}', unicode: true);
final _latin = RegExp(r'\p{Script=Latin}', unicode: true);

/// The writing system a name is in, by the letters it has.
String scriptOf(String name) {
  if (_hangul.hasMatch(name)) return 'hangul';
  if (_kana.hasMatch(name)) return 'kana';
  if (_han.hasMatch(name)) return 'han';
  if (_cyrillic.hasMatch(name)) return 'cyrillic';
  if (_thai.hasMatch(name)) return 'thai';
  if (_arabic.hasMatch(name)) return 'arabic';
  return _latin.hasMatch(name) ? 'latin' : 'other';
}

/// Scripts a site in [languages] lists titles in. Latin always: sites everywhere list English
/// and romanized titles.
Set<String> scriptsFor(Set<String> languages) => {
      'latin',
      for (final l in languages)
        ...switch (l) {
          'ko' => ['hangul'],
          'ja' => ['kana', 'han'],
          'zh' => ['han'],
          'ru' || 'uk' || 'be' || 'bg' || 'sr' || 'mk' || 'kk' => ['cyrillic'],
          'th' => ['thai'],
          'ar' || 'fa' || 'ur' => ['arabic'],
          _ => const <String>[],
        },
    };
