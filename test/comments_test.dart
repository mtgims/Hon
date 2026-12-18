import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// A comment that excuses a shortcut lets the shortcut stay and get copied. The fix is the real
// change, not a note about it.
final _excuse = RegExp(
    r'\b(for now|for the time being|hacky?|kludge|todo|fixme|good enough|quick fix|for simplicity|band-?aid|until we|not ideal)\b',
    caseSensitive: false);

const _roots = ['lib', 'test', 'tool', 'packages', 'android', 'ios', 'linux', 'windows', 'macos'];
const _slashes = {'dart', 'c', 'h', 'cc', 'cpp', 'm', 'mm', 'kt', 'kts', 'swift', 'rs', 'js', 'ts'};
const _hashes = {'sh', 'py'};
final _skip = RegExp(r'(^|/)(third_party|build|\.dart_tool|ephemeral|flutter|Pods|\.gradle|target|node_modules)(/|$)');

String? _comment(String line, String ext) {
  if (_hashes.contains(ext)) {
    final i = line.indexOf('#');
    return i < 0 ? null : line.substring(i + 1);
  }
  final i = line.indexOf('//');
  if (i >= 0) return line.substring(i + 2);
  final t = line.trimLeft();
  return t.startsWith('/*') || t.startsWith('*') ? t : null;
}

void main() {
  test('no comment excuses a shortcut', () {
    final found = <String>[];
    for (final root in _roots.where((r) => Directory(r).existsSync())) {
      for (final f in Directory(root).listSync(recursive: true, followLinks: false).whereType<File>()) {
        final path = f.path.replaceAll(r'\', '/');
        final ext = path.split('.').last;
        if (_skip.hasMatch(path) || path == 'test/comments_test.dart' || !(_slashes.contains(ext) || _hashes.contains(ext))) continue;
        for (final (i, line) in f.readAsLinesSync().indexed) {
          final c = _comment(line, ext);
          if (c != null && _excuse.hasMatch(c)) found.add('$path:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(found, isEmpty, reason: 'do the real fix, or ask; a comment may give a reason the code can\'t, not an excuse');
  });

  test('an excuse in a comment is caught, a reason is not', () {
    expect(_excuse.hasMatch(_comment('  x = 1; // simpler this way for now', 'dart')!), isTrue);
    expect(_excuse.hasMatch(_comment('# TODO: retry', 'sh')!), isTrue);
    expect(_excuse.hasMatch(_comment(' * a hack around the old API', 'c')!), isTrue);
    expect(_excuse.hasMatch(_comment('// The site sends dates day-first.', 'dart')!), isFalse);
    expect(_comment("final s = 'good enough';", 'dart'), isNull);
  });
}
