// Wording and menu rules shared by the UI audit (screens as drawn) and the style test
// (strings in the source).
import 'package:hon/core/l10n.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

/// Capitalised wherever they appear.
const properNouns = {
  'Hon', 'iOS', 'iPhone', 'iPad', 'MangaBaka', 'Nostr', 'Android', 'Linux', 'Windows', 'macOS', 'Apple', 'Google', 'GitHub', 'Flutter',
  'CBZ', 'ZIP', 'JSON', 'URL', 'HTTP', 'HTTPS', 'DNS', 'SOCKS', 'API', 'AVIF', 'PDF', 'PNG', 'JPEG', 'WebP', 'ID', 'UI', 'OK',
  'Cloudflare', 'Chrome', 'Chrome’s', 'Apple’s', 'Cronet', 'URLSession', 'WebView', 'WebKitGTK', 'WebView2', 'QuickJS', 'JavaScript', 'MIT', 'BSD', 'GPL', 'English', 'Japanese',
  'E-Hentai', 'ExHentai', 'nHentai', 'MangaDex', 'Comix', 'MangaDot', 'Kagane', 'MangaFire', 'Atsumaru', 'WEBTOONS', 'Madara',
  'Example', 'Reading', 'Plan', 'Someone', 'Shift', 'Ctrl', 'Alt', 'Esc', 'Enter', 'Space', 'Tab', 'Home', 'End',
  'PgUp', 'PgDn', 'Page', 'Up', 'Down', 'Left', 'Right', 'Backspace', 'Delete', 'F11', 'Mihon', 'Tachiyomi', 'Settings', 'Wi-Fi',
  'Library', 'Browse', 'Extensions', 'Downloads', 'Updates', 'History', 'Filters', 'Feeds', 'Favorites', 'Search', 'Collection',
  'Appearance', 'Reader', 'Navigation', 'Privacy', 'Network', 'About', 'Interface', 'Content', 'System', 'Shortcuts', 'Saved', 'Queue',
};

/// A proper noun, or a word of one in the language shown (“Listas”, “Mayús”).
bool _isName(String w) => properNouns.contains(w) || properNouns.any((n) => tr(n) != n && tr(n).split(' ').contains(w));

/// Words that destroy what the user has; their menu rows are red.
final _destroys = RegExp(r'^(Delete|Erase|Uninstall|Reset|Wipe|Clear all|Remove all|Forget)\b');

/// Problems with one label, tooltip or title as a person reads it.
List<String> wordingProblems(String s) {
  final out = <String>[];
  if (s != s.trim()) out.add('leading or trailing space');
  if (s.contains('  ')) out.add('double space');
  if (s.contains('...')) out.add('three dots; use …');
  if (RegExp(r'[.:]$').hasMatch(s) && !s.contains(' ') ) out.add('ends in punctuation');
  final host = RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$').hasMatch(s);
  if (s.isNotEmpty && RegExp(r'^[a-z]').hasMatch(s) && !host && !properNouns.any(s.startsWith)) out.add('starts lowercase');
  // Sentence case: "Open in browser", not "Open In Browser".
  // Shortcuts in brackets and quoted names are as they are.
  final words = s.replaceAll(RegExp(r'\([^)]*\)|“[^”]*”|"[^"]*"'), '').split(RegExp(r'[\s/]+'));
  var after = false;
  for (final (i, w) in words.indexed) {
    final clean = w.replaceAll(RegExp(r'^[("“‘]+|[)"”’,.:;!?…]+$'), '');
    if (i > 0 && !after && clean.length > 1 && RegExp(r'^[A-Z][a-z]').hasMatch(clean) && !_isName(clean)) {
      out.add('Title Case ("$clean"); use sentence case');
      break;
    }
    // A new sentence or a name after these.
    after = w.endsWith(':') || w.endsWith('.') || w == '·' || w == '›' || w == '-' || w == '—';
  }
  return out;
}

/// Problems with one menu as opened.
List<String> menuProblems(List<MenuAct> items) {
  final out = <String>[];
  final rows = items.where((i) => !i.divider && !i.header).toList();
  if (rows.isEmpty) out.add('menu has no entries');
  final labels = <String>{};
  for (final i in rows) {
    if (i.label.trim().isEmpty) out.add('menu entry without a label');
    if (!labels.add(i.label)) out.add('menu lists "${i.label}" twice');
    for (final w in wordingProblems(i.label)) {
      out.add('menu entry "${i.label}": $w');
    }
    if (_destroys.hasMatch(i.label) && !i.danger && i.run != null) out.add('menu entry "${i.label}" destroys data but is not red (danger)');
  }
  for (final (n, i) in items.indexed) {
    if (i.divider && (n == 0 || n == items.length - 1)) out.add('menu starts or ends with a divider');
    if (i.divider && n > 0 && items[n - 1].divider) out.add('two dividers in a row');
    if (i.header && (n == items.length - 1 || items[n + 1].header || items[n + 1].divider)) out.add('heading "${i.label}" has nothing under it');
  }
  // A sheet lines text up after the icons; rows without one stick out.
  // A tick alone (a list of choices) doesn't count as an icon.
  final plain = rows.where((i) => !i.quick);
  final withIcon = plain.where((i) => i.icon != null).length;
  if (withIcon > 0 && withIcon < plain.length) {
    final missing = plain.where((i) => i.icon == null).map((i) => '"${i.label}"').join(', ');
    out.add('some entries have icons and some not ($missing)');
  }
  return out;
}

/// The same icon for two different actions across menus reads as the same action. A
/// section's own icon may mark anything about that section.
List<String> iconProblems(Map<String, List<MenuAct>> menus, {Set<IconData> free = const {}}) {
  final byIcon = <IconData, Map<String, String>>{};
  for (final m in menus.entries) {
    for (final i in m.value) {
      if (i.icon == null || i.header || i.divider || free.contains(i.icon)) continue;
      (byIcon[i.icon!] ??= {})[_verb(i.label)] = '"${i.label}" in ${m.key}';
    }
  }
  return [
    for (final e in byIcon.entries)
      if (e.value.length > 1 && !_sameIdea(e.value.keys)) 'one icon (${e.key.codePoint.toRadixString(16)}) for different actions: ${e.value.values.join('; ')}',
  ];
}

String _verb(String label) => label.split(' ').first.toLowerCase().replaceAll(RegExp(r'[^\p{L}\d-]', unicode: true), '');

/// Verbs that may share an icon.
const _alike = [
  {'delete', 'remove', 'uninstall'},
  {'open', 'read', 'continue', 'start'},
  {'select', 'choose'},
  {'download', 'save'},
  {'add', 'new'},
  {'refresh', 'rescan', 'reload', 'check'},
  {'import', 'install'},
  {'edit', 'change'},
  // Spanish
  {'borrar', 'quitar', 'desinstalar'},
  {'abrir', 'leer', 'continuar', 'seguir', 'empezar'},
  {'seleccionar', 'elegir'},
  {'descargar', 'guardar'},
  {'agregar', 'añadir', 'nueva', 'nuevo'},
  {'actualizar', 'escanear', 'recargar', 'revisar', 'comprobar'},
  {'importar', 'instalar'},
  {'editar', 'cambiar'},
];
bool _sameIdea(Iterable<String> verbs) => verbs.length < 2 || _alike.any((s) => s.containsAll(verbs));
