import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// tool/*.dart run with plain `dart` (release builds, CI's update test), where dart:ui and Flutter
// don't exist. Session 32's l10n import broke tool/update_manifest.dart that way unnoticed.
void main() {
  test('tools reach no Flutter library through their imports', () {
    final importRe = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''', multiLine: true);
    final bad = <String>[];
    for (final tool in Directory('tool').listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final seen = <String>{}, todo = [tool.path], from = <String, String>{};
      while (todo.isNotEmpty) {
        final path = todo.removeLast();
        if (!seen.add(path)) continue;
        for (final m in importRe.allMatches(File(path).readAsStringSync())) {
          final uri = m[1]!;
          if (uri == 'dart:ui' || uri.startsWith('package:flutter/') || uri.startsWith('package:material_ui/')) {
            var chain = [path], at = path;
            while (from[at] != null) {
              chain.insert(0, at = from[at]!);
            }
            bad.add('${chain.join(' → ')} imports $uri');
            continue;
          }
          final String next;
          if (uri.startsWith('package:hon/')) {
            next = 'lib/${uri.substring(12)}';
          } else if (!uri.contains(':')) {
            next = File(path).parent.uri.resolve(uri).toFilePath();
          } else {
            continue;
          }
          final rel = next.startsWith(Directory.current.path) ? next.substring(Directory.current.path.length + 1) : next;
          from.putIfAbsent(rel, () => path);
          todo.add(rel);
        }
      }
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
