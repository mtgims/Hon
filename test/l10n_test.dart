import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/locale.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/l10n/es.dart';

/// Every English text Hon shows: literals passed to tr/plural/trKey, the settings table and the
/// enum names shown with a context. Values: null for a plain text, the singular for a plural.
Map<String, String?> englishTexts() {
  final out = <String, String?>{};
  final str = r"'((?:[^'\\\n]|\\.)*)'" '|' r'"((?:[^"\\\n]|\\.)*)"';
  String text(RegExpMatch m, int a) => (m[a] ?? m[a + 1]!).replaceAll(r"\'", "'").replaceAll(r'\"', '"').replaceAll(r'\n', '\n').replaceAll(r'\$', r'$');
  final trCall = RegExp(r'\btr(?:Key)?\(\s*(?:' + str + r')(?:\s*,\s*(?:const\s*)?\{[^{}]*\}\s*,\s*(?:' + str + r'))?');
  final pluralCall = RegExp(r'\bplural\(\s*[^,]+,\s*(?:' + str + r')\s*,\s*(?:' + str + r')');
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    final src = f.readAsStringSync();
    for (final m in trCall.allMatches(src)) {
      final en = text(m, 1);
      out[m[3] == null && m[4] == null ? en : '$en|${text(m, 3)}'] = null;
    }
    for (final m in pluralCall.allMatches(src)) {
      out[text(m, 3)] = text(m, 1);
    }
  }
  for (final o in options) {
    for (final t in [o.group, o.title, o.help, ...o.choices.values]) {
      if (t.isNotEmpty && !languages.containsValue(t)) out.putIfAbsent(t, () => null);
    }
  }
  for (final a in BlAction.values) {
    out['${a.name}|action'] = null;
  }
  for (final s in DlStatus.values) {
    out['${s.name}|status'] = null;
  }
  return out;
}

void main() {
  final en = englishTexts();
  final placeholder = RegExp(r'\{(\w+)\}');
  Set<String> holes(String s) => {for (final m in placeholder.allMatches(s)) m[1]!};

  for (final (name, words) in [('es-419', es419), ('es-ES', esES)]) {
    group(name, () {
      test('translates every text', () {
        final missing = [for (final k in en.keys) if (!words.containsKey(k)) k];
        final path = Platform.environment['L10N_MISSING'];
        if (missing.isNotEmpty && path != null) {
          File(path).writeAsStringSync(const JsonEncoder.withIndent('  ').convert({for (final k in missing) k: en[k]}));
        }
        expect(missing, isEmpty, reason: '${missing.length} without a translation (L10N_MISSING=file lists them)');
      });

      test('keeps the placeholders and plural forms', () {
        for (final MapEntry(:key, :value) in words.entries) {
          final english = key.split('|').first;
          final forms = value is List ? value.cast<String>() : [value as String];
          if (en[key] != null) expect(value, isA<List>(), reason: '“$key” is a plural');
          for (final f in forms) {
            expect(holes(f).difference(holes(english).union({'n'})), isEmpty, reason: '“$f” has a placeholder “$english” lacks');
          }
        }
      });
    });
  }

  test('has no translations of texts Hon no longer shows', () {
    expect([for (final k in es419.keys) if (!en.containsKey(k)) k], isEmpty);
  });

  test('tr fills placeholders and picks plural forms', () {
    setLanguage('en');
    expect(tr('Version {version}', {'version': '1.2'}), 'Version 1.2');
    expect(plural(1, '1 page', '{n} pages'), '1 page');
    expect(plural(3, '1 page', '{n} pages'), '3 pages');
    setLanguage('es-419');
    expect(tr('Version {version}', {'version': '1.2'}), 'Versión 1.2');
    expect(plural(3, '1 page', '{n} pages'), '3 páginas');
    setLanguage('en');
  });

  test('the system language picks the closest translation', () {
    expect(systemLanguage(const Locale('es', 'MX')), 'es-419');
    expect(systemLanguage(const Locale('es')), 'es-419');
    expect(systemLanguage(const Locale('es', 'ES')), 'es-ES');
    expect(systemLanguage(const Locale('pt', 'BR')), 'en');
  });

  test("Settings has one name in each Spanish", () {
    expect((es419['Settings'], es419['Search settings']), ('Configuración', 'Buscar en la configuración'));
    expect((esES['Settings'], esES['Search settings']), ('Ajustes', 'Buscar en ajustes'));
  });
}
