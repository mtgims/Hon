// Reads the UI's source and holds it to Hon's scales (lib/ui/tokens.dart) and wording, so
// new screens look, move and read like the rest. Screens as drawn are checked by
// ui_audit_test.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_rules.dart';

final files = [
  for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>())
    if (f.path.endsWith('.dart') && !f.path.endsWith('tokens.dart')) f,
  File('lib/main.dart'),
];

/// `file:line: text` for each line of the UI matching [re], minus [except].
List<String> lines(RegExp re, {bool Function(String file, String line)? except}) => [
      for (final f in files)
        for (final (i, l) in f.readAsLinesSync().indexed)
          if (re.hasMatch(l) && !(except?.call(f.path, l) ?? false)) '${f.path}:${i + 1}: ${l.trim()}',
    ];

/// The string literals passed as [arg] (a call like `MenuAct(` or a name like `tooltip:`).
Iterable<(String, String)> literals(String arg) sync* {
  final re = RegExp('${RegExp.escape(arg)}\\s*(?:Icons\\.\\w+,\\s*)?\'((?:[^\'\\\\]|\\\\.)*)\'');
  for (final f in files) {
    for (final m in re.allMatches(f.readAsStringSync())) {
      // Cut short by a quote inside an interpolation: can't be read here.
      if ('{'.allMatches(m.group(1)!).length != '}'.allMatches(m.group(1)!).length) continue;
      // Interpolations stand for names and numbers.
      final s = m.group(1)!.replaceAll(RegExp(r'\$\{[^}]*\}|\$\w+'), 'X').replaceAll(r"\'", "'");
      if (s.isNotEmpty) yield ('${f.path}: ', s);
    }
  }
}

void main() {
  test('corners come from Radii', () {
    expect(lines(RegExp(r'circular\(\d')), isEmpty, reason: 'use Radii.xs … Radii.xl');
  });

  test('controls in a group are spaced by Gaps', () {
    expect(lines(RegExp(r'Wrap\([^)]*\b(spacing|runSpacing): \d')), isEmpty, reason: 'use Gaps.min');
  });

  test('progress shows through Spinner and ProgressBar, each on a layer of its own', () {
    expect(lines(RegExp(r'\b(CircularProgressIndicator|LinearProgressIndicator|CupertinoActivityIndicator)\b'), except: (f, _) => f.endsWith('controls.dart')),
        isEmpty,
        reason: 'one that spins repaints everything painted with it, every frame');
  });

  test('text is measured through measureText, as it is drawn', () {
    expect(lines(RegExp(r'\bTextPainter\('), except: (f, _) => f.endsWith('kit/measure.dart')), isEmpty,
        reason: 'a TextPainter of its own misses the system bold text and the inherited style, so the box comes out narrower than the text');
  });

  test('covers follow Settings › Cover grid › Layout', () {
    expect(lines(RegExp(r"\blayout: '|\bcaptionHeight\("), except: (f, l) => f.endsWith('kit/grid.dart') || l.contains('height: captionHeight(context),')), isEmpty,
        reason: 'ask GridLayout.of or GridLayout.covers, and GridLayout.heightOf for the room');
  });

  test('toasts go through toast or showToast', () {
    expect(lines(RegExp(r'\.(showSnackBar|hideCurrentSnackBar)\('), except: (f, _) => f.endsWith('ui/widgets.dart')), isEmpty,
        reason: 'one shown by itself waits behind the others, and many in a row go on for minutes');
  });

  test('animations go through Motion, so turning them off stops them all', () {
    expect(
        lines(RegExp(r'(\bduration|transitionDuration|reverseTransitionDuration):\s*(const\s+)?Duration\(milliseconds')),
        isEmpty,
        reason: 'use Motion.of(Motion.fast | medium | slow)');
    expect(lines(RegExp(r'\.(animateTo|animateToPage)\('), except: (_, l) => l.contains('Duration.zero')), isEmpty,
        reason: 'use Motion.scroll / Motion.page, which jump when animations are off');
    expect(lines(RegExp(r"'theme\.animations'"), except: (f, _) => f.endsWith('main.dart')), isEmpty, reason: 'ask Motion.on');
  });

  test('sheets, dialogs and menus follow the animations setting too', () {
    final bad = <String>[];
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in RegExp(r'\b(showDialog|showModalBottomSheet|showMenu)\b(<[^(]*>)?\(').allMatches(src)) {
        // The call's own arguments, up to its builder.
        final args = src.substring(m.end, (src.indexOf('builder', m.end) + 1).clamp(m.end, src.length));
        final line = src.substring(0, m.start).split('\n').length;
        if (!args.contains('Motion.popup')) bad.add('${f.path}:$line: ${m.group(1)}');
      }
    }
    expect(bad, isEmpty, reason: 'pass Motion.popup as its animation style');
  });

  test('menus and choice fields are the app\'s own', () {
    expect(lines(RegExp(r'\b(DropdownButton|DropdownButtonFormField|DropdownMenu|PopupMenuButton|MenuAnchor|showMenu)\b')), isEmpty,
        reason: 'use showActions, MenuButton or ChoiceField');
  });

  test('panels go through showPanel, which opens a window on computers', () {
    expect(lines(RegExp(r'\bshowModalBottomSheet\b'), except: (f, _) => f.endsWith('kit/menus.dart')), isEmpty, reason: 'use showPanel or showActions');
  });

  test('text sizes come from the theme', () {
    expect(lines(RegExp(r'fontSize:\s*\d'), except: (f, _) => f.endsWith('main.dart')), isEmpty,
        reason: 'use a textTheme style, RowText or TextSizes');
  });

  test('colours come from the theme', () {
    expect(lines(RegExp(r'(?<![\w.])Colors\.(?!transparent|black|white)\w+')), isEmpty, reason: 'use the colour scheme or StatusColors');
    expect(lines(RegExp(r'Color\(0x'), except: (f, _) => f.endsWith('main.dart')), isEmpty, reason: 'use the colour scheme or StatusColors');
  });

  test('labels, tooltips and titles are worded alike', () {
    final bad = <String>[];
    for (final arg in ['MenuAct(', 'MenuAct.header(', 'tooltip:', 'MenuButton(', 'BarAction(', 'PaneButton(', 'title:', 'label:', 'Tab(text:']) {
      for (final (at, s) in literals(arg)) {
        for (final w in wordingProblems(s)) {
          bad.add('$at$arg "$s": $w');
        }
      }
    }
    expect(bad, isEmpty);
  });

  test('an icon means one place in the sidebar and settings', () {
    final named = <IconData, String>{};
    final bad = <String>[];
    for (final (name, icon) in [for (final s in sections.values) (s.$1, s.$2), for (final p in settingsPages) (p.name, p.icon)]) {
      final before = named[icon];
      if (before != null && before != name) bad.add('"$name" has the icon of "$before"');
      named[icon] = name;
    }
    expect(bad, isEmpty);
  });

  test('UI text quotes with “ ”', () {
    // A straight quote just before a name put into the text.
    expect(lines(RegExp("'[^'\"]*\"\\\$"), except: (f, _) => f.endsWith('web_login.dart')), isEmpty);
  });

  test('dialog buttons say what they do', () {
    // "OK" only acknowledges; a choice names its action.
    expect(lines(RegExp(r"\b(confirm|promptText)\(.*\bok: 'OK'")), isEmpty);
    expect(lines(RegExp(r"Text\('(Yes|No)'\)")), isEmpty, reason: 'name the action instead of Yes or No');
  });

  // A row is its title and its control; help only for a format, a state or a real warning, in a
  // few words.
  test('help text is rare and short', () {
    final helped = options.where((o) => o.help.isNotEmpty).toList();
    expect(helped.length, lessThanOrEqualTo(12), reason: 'settings with help: ${helped.map((o) => o.key)}');
    for (final o in helped) {
      if (RegExp(r'^(\{\w+\}\s*)+$').hasMatch(o.help)) continue; // a template's placeholders
      expect(o.help.length, lessThanOrEqualTo(40), reason: '${o.key}: "${o.help}"');
    }
    for (final (f, s) in literals('help:')) {
      expect(s.length, lessThanOrEqualTo(60), reason: '$f"$s"');
      expect('. '.allMatches(s).length, lessThanOrEqualTo(1), reason: '$f"$s": one sentence');
    }
    for (final (f, s) in literals('EmptyState(')) {
      expect(s.length <= 40 && !s.contains(r'\n'), isTrue, reason: '$f"$s": one short line');
    }
    expect(lines(RegExp(r'Text\(c\.help')), isEmpty, reason: 'settings categories have no subtitles');
  });

  test('what a hold does, a right-click does too', () {
    final alone = <String>[];
    for (final f in Directory('lib/ui').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final l = f.readAsLinesSync();
      for (final (i, line) in l.indexed) {
        final hold = RegExp(r'^( *)onLongPress: ').firstMatch(line);
        // The widget's other arguments are as far in, above and below.
        if (hold == null) continue;
        final by = hold[1]!, within = <String>[];
        for (final step in const [-1, 1]) {
          for (var k = i + step; k >= 0 && k < l.length && (l[k].startsWith(by) || l[k].isEmpty); k += step) {
            within.add(l[k]);
          }
        }
        if (!within.any((x) => x.startsWith('${by}onSecondaryTap') || x.startsWith('${by}excludeSemantics: true') || x.startsWith('${by}onLongPressHint'))) alone.add('${f.path}:${i + 1}');
      }
    }
    expect(alone, isEmpty, reason: 'a hold needs an onSecondaryTapUp beside it');
  });

  test('settings are titled, helped and offered alike', () {
    final bad = <String>[];
    final titles = <String, String>{};
    for (final o in options) {
      for (final w in wordingProblems(o.title)) {
        bad.add('${o.key} title "${o.title}": $w');
      }
      final before = titles['${o.group}/${o.title}'];
      if (before != null) bad.add('${o.key} and $before are both "${o.title}" in ${o.group}');
      titles['${o.group}/${o.title}'] = o.key;
      if (o.help.endsWith('.')) bad.add('${o.key} help ends in a full stop; the others don\'t');
      if (o.help.contains('...')) bad.add('${o.key} help has three dots; use …');
      for (final c in o.choices.values) {
        for (final w in wordingProblems(c)) {
          bad.add('${o.key} choice "$c": $w');
        }
      }
      if (o.type == SType.choice && o.choices.isEmpty && !o.open) bad.add('${o.key} is a choice with nothing to choose');
    }
    expect(bad, isEmpty);
  });

  test('settings screens are marked, so their groups are drawn alike', () {
    // The Settings tab marks every page in it; these can also be opened from elsewhere.
    const screens = {
      'lib/ui/settings_screen.dart': ['_SettingsScreenState', 'CategoriesScreen'],
      'lib/ui/extensions_screen.dart': ['ExtensionsScreen', '_RepoPageState', '_ExtensionPageState', '_AddSiteScreenState'],
      'lib/ui/mihon_screen.dart': ['_MihonScreenState'],
    };
    final bad = <String>[];
    for (final MapEntry(key: path, value: classes) in screens.entries) {
      final src = File(path).readAsStringSync();
      for (final c in classes) {
        final start = src.indexOf(RegExp('class $c\\b'));
        final end = src.indexOf('\nclass ', start + 1);
        final body = src.substring(start, end < 0 ? src.length : end);
        if (start < 0 || !RegExp(r'Widget build\(BuildContext context\) => SettingsLook\(').hasMatch(body)) bad.add('$path: $c');
      }
    }
    expect(bad, isEmpty);
  });
}
