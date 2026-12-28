import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/rule_editor.dart';
import 'package:hon/ui/rules_table.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

void main() {
  Finder row(String text) => find.descendant(of: find.byType(RulesTable), matching: find.text(text));
  final pattern = find.descendant(of: find.byType(RulePanel), matching: find.widgetWithText(TextFormField, 'Pattern'));
  Finder button(String text) => find.descendant(of: find.byType(RulePanel), matching: find.text(text));
  String typed(WidgetTester t) => t.widget<EditableText>(find.descendant(of: pattern, matching: find.byType(EditableText))).controller.text;

  Future<void> open(WidgetTester t, List<BlRule> rules, {Size size = const Size(1700, 1000)}) async {
    await start(t, size: size);
    await show(t, rules);
  }

  List<BlRule> three() => [BlRule(pattern: 'one'), BlRule(pattern: 'two', action: BlAction.blur), BlRule(pattern: 'three')];
  List<String> patterns() => [for (final r in app.settings.rules) r.pattern];

  testWidgets('a click shows a rule beside the table, and Save changes that one', (t) async {
    await open(t, three());
    expect(typed(t), 'one');
    await t.tap(row('two'));
    await t.pumpAndSettle();
    expect(typed(t), 'two');
    await t.enterText(pattern, 'zwei');
    await t.pumpAndSettle();
    expect(patterns(), ['one', 'two', 'three'], reason: 'nothing changes before Save');
    await t.tap(button('Save'));
    await t.pumpAndSettle();
    expect(patterns(), ['one', 'zwei', 'three']);
    expect(app.settings.rules[1].action, BlAction.blur);
    expect(typed(t), 'zwei', reason: 'it stays the one shown');
  });

  testWidgets('on a phone, thousands of rules build only what is on screen, and can be searched', (t) async {
    await start(t, layout: 'touch', size: const Size(400, 850));
    await show(t, [for (var i = 0; i < 1000; i++) BlRule(pattern: 'rule $i', list: i.isEven ? 'Even' : 'Odd')]);
    expect(find.byIcon(Icons.delete_outline, skipOffstage: false).evaluate().length, inInclusiveRange(1, 40));
    expect(find.text('Even (500)'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'Filter rules'), 'rule 999');
    await t.pumpAndSettle();
    expect(find.text('rule 999'), findsWidgets);
    expect(find.text('Even (500)'), findsNothing);
    await t.enterText(find.widgetWithText(TextField, 'Filter rules'), 'nowhere');
    await t.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget);
  });

  // A linked device's changes come in whole: every rule a new one, some gone, some before it.
  for (final size in const [Size(1700, 1000), Size(1000, 900)]) {
    testWidgets('rules from another device while one is edited stay, and the edit lands on its own (${size.width.toInt()} px)', (t) async {
      await open(t, three(), size: size);
      final beside = find.byType(RulePanel).evaluate().isNotEmpty;
      final field = beside ? pattern : find.widgetWithText(TextFormField, 'Pattern');
      await t.tap((beside ? row('two') : find.text('two')).first);
      await t.pumpAndSettle();
      await t.enterText(field, 'zwei');
      await t.pumpAndSettle();
      app.settings.setAll({'rules': [for (final p in ['new', 'one', 'two', 'later']) (BlRule(pattern: p)..action = p == 'two' ? BlAction.blur : BlAction.hide).toJson()]});
      await t.pumpAndSettle();
      await t.tap(find.text('Save').last);
      await t.pumpAndSettle();
      expect(patterns(), ['new', 'one', 'zwei', 'later']);
    });
  }

  testWidgets('changes not saved are kept while another rule is looked at, and can be dropped', (t) async {
    await open(t, three());
    await t.enterText(pattern, 'uno');
    await t.pumpAndSettle();
    await t.tap(row('two'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Not saved'), findsOneWidget);
    await t.tap(row('one'));
    await t.pumpAndSettle();
    expect(typed(t), 'uno');
    await t.tap(find.byTooltip('Discard changes'));
    await t.pumpAndSettle();
    expect(typed(t), 'one');
    expect(find.byTooltip('Not saved'), findsNothing);
  });

  testWidgets('a rule turned off in the table stays off when its other changes are saved', (t) async {
    await open(t, three());
    await t.enterText(pattern, 'uno');
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(RulesTable), matching: find.bySemanticsLabel('Use rule one')).first);
    await t.pumpAndSettle();
    expect(app.settings.rules.first.enabled, isFalse);
    await t.tap(button('Save'));
    await t.pumpAndSettle();
    expect(app.settings.rules.first.pattern, 'uno');
    expect(app.settings.rules.first.enabled, isFalse);
  });

  testWidgets('a new rule is made beside the table, the first one too', (t) async {
    await open(t, const []);
    expect(find.byType(RulePanel), findsNothing);
    await t.tap(find.text('New rule'));
    await t.pumpAndSettle();
    await t.enterText(pattern, 'glasses');
    await t.pumpAndSettle();
    await t.tap(button('Save'));
    await t.pumpAndSettle();
    expect(patterns(), ['glasses']);
    expect(row('glasses'), findsOneWidget);
  });

  testWidgets('New rule is ready to type in, after a click on another rule too', (t) async {
    await open(t, three());
    await t.tap(row('two'));
    await t.pumpAndSettle();
    await t.tap(find.text('New rule'));
    await t.pumpAndSettle();
    expect(t.widget<EditableText>(find.descendant(of: pattern, matching: find.byType(EditableText))).focusNode.hasFocus, isTrue);
  });

  testWidgets('several picked with Ctrl+click are turned off, and deleted, together', (t) async {
    await open(t, three());
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(row('three'));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget, reason: 'the one shown joins');
    await t.tap(find.text('Turn off'));
    await t.pumpAndSettle();
    expect([for (final r in app.settings.rules) r.enabled], [false, true, false]);
    await t.tap(find.descendant(of: find.byType(SelectionScope), matching: find.text('Delete')));
    await t.pumpAndSettle();
    expect(patterns(), ['two']);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(patterns(), ['one', 'two', 'three']);
  });

  testWidgets('a rule says how many titles of the library it matches, off or not', (t) async {
    await start(t, size: const Size(1700, 1000));
    for (final (i, tag) in ['cats', 'cats', 'dogs'].indexed) {
      app.shelf.add(Gallery(source: 's', id: '$i', title: 'T$i', tags: [Tag.parse('tag:$tag')]));
    }
    await show(t, [BlRule(pattern: 'cats', enabled: false), BlRule(pattern: 'birds')]);
    expect(row('2 titles'), findsOneWidget);
    expect(row('0 titles'), findsNothing);
  });

  testWidgets('a narrow window opens the editor over the page', (t) async {
    await open(t, three(), size: const Size(900, 860));
    expect(find.byType(RulePanel), findsNothing);
    await t.tap(row('two'));
    await t.pumpAndSettle();
    expect(find.byType(RuleEditor), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

Future<void> show(WidgetTester t, List<BlRule> rules) async {
  addTearDown(() => t.pumpWidget(const SizedBox()));
  app.settings
    ..nav = ['library', 'blacklist', 'settings']
    ..rules = rules;
  await t.pumpWidget(const ReaderApp());
  await t.pumpAndSettle();
  nav.go('blacklist');
  await t.pumpAndSettle();
}
