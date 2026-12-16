import '../l10n/es.dart';

/// Languages Hon is translated to, each named in itself.
const languages = <String, String>{
  'en': 'English',
  'es-419': 'Español (Latinoamérica)',
  'es-ES': 'Español (España)',
};

/// The language shown: a key of [languages].
String get language => _language;
var _language = 'en';
Map<String, Object> _words = const {};

/// [choice] is Settings › Appearance › Language: `system` or a key of [languages]; [system] is
/// what `system` means (systemLanguage in locale.dart, kept apart so plain Dart tools can use this).
void setLanguage(String choice, {String system = 'en'}) {
  final l = languages.containsKey(choice) ? choice : system;
  _language = l;
  _words = switch (l) {
    'es-419' => es419,
    'es-ES' => esES,
    _ => const {},
  };
}

/// [en] in the user's language. `{name}` in it takes `args['name']`. [of] tells apart one English
/// text that translates two ways ("Read" the button, "Read" the state).
String tr(String en, [Map<String, Object?> args = const {}, String? of]) {
  final t = _words[of == null ? en : '$en|$of'];
  return _fill(t is String ? t : en, args);
}

/// [one] or [other] by [n], in the user's language; `{n}` is [n]. The translation of [other]
/// is a list: one form for each of the language's plural cases.
String plural(int n, String one, String other, [Map<String, Object?> args = const {}]) {
  final t = _words[other];
  final forms = t is List ? t.cast<String>() : [one, other];
  return _fill(n == 1 ? forms.first : forms.last, {'n': n, ...args});
}

/// "a, b and c" in the user's language.
String listed(List<String> names) =>
    names.length == 1 ? names.single : tr('{list} and {last}', {'list': names.take(names.length - 1).join(', '), 'last': names.last});

/// Marks [en] as text translated where it's shown (with [tr]), so the translation test finds it.
String trKey(String en) => en;

String _fill(String s, Map<String, Object?> args) {
  if (args.isEmpty || !s.contains('{')) return s;
  return s.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => args.containsKey(m[1]) ? '${args[m[1]]}' : m[0]!);
}
