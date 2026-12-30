import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/db.dart';
import 'package:hon/core/hon_db.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/store.dart';
import 'package:hon/core/sync.dart';
import 'package:path/path.dart' as p;

import 'support/device.dart';

List<String> rules(Device d) => [for (final r in d.settings.rules) r.pattern];
void rule(Device d, String pattern) => d.settings.rules = [...d.settings.rules, BlRule(pattern: pattern)];
void setRules(Device d, List<String> patterns) => d.settings.rules = [for (final p in patterns) BlRule(pattern: p)];
FeedTab tab(String name) => FeedTab(name, 'all', SearchQuery(text: name));

/// A device whose hon.db and settings are files in [dir], as after a start of Hon.
Future<Device> onDisk(Directory dir) async {
  final s = Settings(JsonFile(p.join(dir.path, 'settings.json')));
  await s.load();
  return Device.make(settings: s, file: await Db.open(p.join(dir.path, 'hon.db'), honSchema));
}

void main() {
  test('rules, lists that are off, adult tags, feeds, searches and catalogue tabs go both ways; how filters behave stays', () async {
    final a = await Device.make(), b = await Device.make();
    rule(a, 'x');
    a.settings
      ..disabledLists = {'Loud'}
      ..set('bl.adultTags', 'mature')
      ..set('bl.adult', 'hide')
      ..set('bl.library', true)
      ..tabs = [tab('one'), tab('two')];
    b.settings
      ..saved = [tab('s')]
      ..catalogueTabs = [const CatalogueTab('Mine', CatalogueQuery())];
    await swap(a, b);
    for (final d in [a, b]) {
      final s = d.settings;
      expect(rules(d), ['x']);
      expect([s.disabledLists, s.s('bl.adultTags')], [{'Loud'}, 'mature']);
      expect([for (final t in [...s.tabs, ...s.saved]) t.name], ['one', 'two', 's']);
      expect([for (final t in s.catalogueTabs) t.name], ['Mine']);
    }
    expect((b.settings.s('bl.adult'), b.settings.b('bl.library')), ('show', false));
  });

  test('a removal goes, an edit replaces what it was, and so does another order', () async {
    final a = await Device.make(), b = await Device.make();
    a.settings.tabs = [tab('one'), tab('two'), tab('three')];
    await swap(a, b);
    a.settings.tabs = [tab('three'), tab('ONE')];
    await b.from(a);
    expect([for (final t in b.settings.tabs) t.name], ['three', 'ONE']);
    b.settings.tabs = [...b.settings.tabs]..[1] = tab('Last');
    await a.from(b);
    expect([for (final t in a.settings.tabs) t.name], ['three', 'Last']);
  });

  test('edits of different rules on two devices both stay, and the same rule made on each is there once', () async {
    final a = await Device.make(), b = await Device.make();
    setRules(a, ['x', 'y']);
    await swap(a, b);
    setRules(a, ['x2', 'y', 'same']);
    setRules(b, ['x', 'y2', 'same']);
    await swap(a, b);
    expect(rules(a), rules(b));
    expect(rules(a).toSet(), {'x2', 'y2', 'same'});
    expect(rules(a), hasLength(3));
  });

  test('a rule there twice stays there twice', () async {
    final a = await Device.make(), b = await Device.make();
    setRules(a, ['x', 'x']);
    await swap(a, b);
    expect(rules(b), ['x', 'x']);
    setRules(b, ['x']);
    await a.from(b);
    expect(rules(a), ['x']);
  });

  test('a device that joins gives and gets, and nothing goes', () async {
    final group = await Device.make(), tablet = await Device.make(on: false);
    setRules(group, ['x', 'y', 'shared']);
    await group.sync.note();
    setRules(group, ['x', 'shared']);
    await group.sync.note();
    setRules(tablet, ['y', 'z', 'shared']);
    group.settings.set('bl.adultTags', 'one, two');
    tablet.settings.set('bl.adultTags', 'two, three');
    await tablet.sync.start();
    await tablet.from(group, joining: true);
    await group.from(tablet);
    for (final d in [group, tablet]) {
      expect(rules(d).toSet(), {'x', 'y', 'z', 'shared'});
      expect(rules(d), hasLength(4));
      expect({for (final t in d.settings.s('bl.adultTags').split(',')) t.trim()}, {'one', 'two', 'three'});
    }
    expect(await group.state(), await tablet.state());
  });

  test('with a switch off nothing goes or comes, it is passed on all the same, and on again only adds', () async {
    final a = await Device.make(), b = await Device.make(), c = await Device.make();
    setRules(a, ['x', 'y']);
    await swap(a, b);
    b.settings.set('sync.filters', false);
    setRules(a, ['x', 'new']);
    setRules(b, ['x', 'mine']);
    await swap(a, b);
    expect([rules(a), rules(b)], [['x', 'new'], ['x', 'mine']]);
    await c.from(b);
    expect(rules(c), ['x', 'new']);
    b.settings.set('sync.filters', true);
    await b.sync.follow();
    expect(rules(b).toSet(), {'x', 'new', 'mine'});
    await a.from(b);
    expect(rules(a).toSet(), {'x', 'new', 'mine'});
  });

  test('taking away many rules at once waits for an OK; kept, they come back on the other', () async {
    final a = await Device.make(), b = await Device.make();
    setRules(a, [for (var i = 0; i < 20; i++) 'r$i']);
    await swap(a, b);
    a.settings.rules = [];
    final t = await b.from(a, removals: false);
    expect((t.refused, t.removes), (true, (titles: 0, rules: 20, extensions: 0)));
    expect(rules(b), hasLength(20));
    await b.sync.take((await a.sync.changes()).bytes, keep: true);
    expect(rules(b), hasLength(20));
    await a.from(b);
    expect(rules(a), hasLength(20));
  });

  test('a rule made while changes come in is kept', () async {
    final a = await Device.make(), b = await Device.make();
    setRules(a, ['x']);
    await swap(a, b);
    rule(a, 'theirs');
    final coming = b.from(a);
    rule(b, 'mine');
    await coming;
    await a.from(b);
    expect(rules(b).toSet(), {'x', 'theirs', 'mine'});
    expect(await a.state(), await b.state());
  });

  test('things of a kind made by a newer Hon are passed on, and ones that are damaged refused', () async {
    final a = await Device.make(), b = await Device.make();
    final said = jsonDecode(utf8.decode(gzip.decode((await a.sync.changes()).bytes))) as Map<String, dynamic>;
    Uint8List with_(Map thing) => gzip.encode(utf8.encode(jsonEncode({...said, 'things': [thing]}))) as Uint8List;
    await a.sync.take(with_({'kind': 'later', 'id': 'q', 'at': 5, 'by': 'z', 'value': 7}));
    final on = jsonDecode(utf8.decode(gzip.decode((await a.sync.changes()).bytes))) as Map;
    expect(on['things'], [{'kind': 'later', 'id': 'q', 'at': 5, 'by': 'z', 'value': 7}]);
    for (final bad in [
      {'kind': 'rules', 'id': 'q', 'at': 5, 'by': 'z', 'value': 'x'},
      {'kind': 'rules', 'id': '', 'at': 5, 'by': 'z', 'value': [1]},
      {'kind': '', 'id': 'rules', 'at': 5, 'by': 'z', 'value': 'off'},
    ]) {
      await expectLater(b.sync.take(with_(bad)), throwsFormatException);
    }
  });

  group('on disk', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('hon-things'));
    tearDown(() => dir.deleteSync(recursive: true));
    File file(String n) => File(p.join(dir.path, n));

    Future<Device> restart(Device d) async {
      await d.settings.flush();
      await d.db.close();
      return onDisk(dir);
    }

    test('what changed while Hon was closing is noted at the next start', () async {
      var a = await onDisk(dir);
      final b = await Device.make();
      setRules(a, ['x', 'y']);
      await b.from(a);
      setRules(a, ['x']);
      a = await restart(a);
      await b.from(a);
      expect(rules(b), ['x']);
      await a.db.close();
    });

    for (final (what, spoil) in [
      ('lost', (File f) => f.deleteSync()),
      ('damaged with no copy', (File f) {
        f.writeAsStringSync('{"ru');
        final bak = File('${f.path}.bak');
        if (bak.existsSync()) bak.deleteSync();
      }),
    ]) {
      test('settings that were $what take nothing away anywhere, and come back from the others', () async {
        var a = await onDisk(dir);
        final b = await Device.make();
        setRules(a, ['x', 'y']);
        await swap(a, b);
        await a.settings.flush();
        await a.db.close();
        spoil(file('settings.json'));
        a = await onDisk(dir);
        expect(rules(a), ['x', 'y'], reason: 'hon.db has what was noted');
        await b.from(a);
        expect(rules(b), ['x', 'y']);
        await a.db.close();
      });
    }

    test('settings put back from an older copy lose nothing the others have', () async {
      var a = await onDisk(dir);
      final b = await Device.make();
      setRules(a, ['x']);
      await swap(a, b);
      a = await restart(a);
      setRules(a, ['x', 'later']);
      await swap(a, b);
      await a.settings.flush();
      await a.db.close();
      expect(file('settings.json.bak').existsSync(), isTrue);
      file('settings.json').writeAsStringSync('{"ru');
      a = await onDisk(dir);
      await swap(a, b);
      expect([rules(a), rules(b)], [['x', 'later'], ['x', 'later']]);
      await a.db.close();
    });

    for (final written in [false, true]) {
      test('ended after changes were taken and ${written ? 'before they were noted here' : 'before the settings were written'}, they are followed, not taken for the user’s', () async {
        var a = await onDisk(dir);
        final b = await Device.make();
        setRules(a, ['x', 'y']);
        await swap(a, b);
        setRules(b, ['x', 'z', 'y']);
        await b.sync.note();
        setRules(b, ['z', 'x']);
        await a.settings.flush();
        // One without the settings takes the changes and follows none.
        await Sync(a.shelf, a.history).take((await b.sync.changes()).bytes);
        await a.db.close();
        if (written) {
          final f = file('settings.json'), j = jsonDecode(f.readAsStringSync()) as Map;
          f.writeAsStringSync(jsonEncode({...j, 'rules': b.settings.raw('rules')}));
        }
        a = await onDisk(dir);
        expect(rules(a), ['z', 'x']);
        await b.from(a);
        expect(rules(b), ['z', 'x']);
        await a.db.close();
      });
    }
  });
}
