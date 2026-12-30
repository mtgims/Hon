// The test files of one of several machines that share the suite, for .github/workflows/checks.yml:
//
//   dart tool/test_share.dart 1 4     the first of four shares, one file to a line
//
// Every file is in exactly one share. The slowest go first, each to the share with the least to do,
// so that the shares take about as long as each other.
import 'dart:io';

/// Seconds the slowest files took, side by side with others. A file that isn't here only makes the
/// shares less even.
const _slow = {
  'test/settings_sweep/desktop_pages_test.dart': 285,
  'test/ui_audit/desktop_1400_test.dart': 180,
  'test/settings_sweep/ios_pages_test.dart': 170,
  'test/settings_sweep/android_pages_test.dart': 165,
  'test/settings_sweep/desktop_backups_test.dart': 160,
  'test/settings_sweep/desktop_settings_test.dart': 155,
  'test/settings_sweep/desktop_sections_test.dart': 110,
  'test/library_top_test.dart': 60,
  'test/touch_test.dart': 60,
  'test/sync_near_test.dart': 60,
  'test/extensions_screen_test.dart': 55,
  'test/short_pages_test.dart': 45,
  'test/app_test.dart': 40,
  'test/sync_link_test.dart': 35,
  'test/integration/sync_test.dart': 35,
  'test/reader_end_test.dart': 30,
};

int _seconds(String file) =>
    _slow[file] ?? (file.startsWith('test/ui_audit/') ? 120 : file.startsWith('test/settings_sweep/') ? 55 : 6);

List<List<String>> sharesOf(Iterable<String> files, int count) {
  final sorted = files.toList()
    ..sort((a, b) => _seconds(a) != _seconds(b) ? _seconds(b).compareTo(_seconds(a)) : a.compareTo(b));
  final shares = List.generate(count, (_) => <String>[]), busy = List.filled(count, 0);
  for (final f in sorted) {
    var least = 0;
    for (var i = 1; i < count; i++) {
      if (busy[i] < busy[least]) least = i;
    }
    shares[least].add(f);
    busy[least] += _seconds(f);
  }
  return shares;
}

/// What `flutter test` runs when it's given no files.
List<String> testFiles() => [
      for (final f in Directory('test').listSync(recursive: true))
        if (f is File && f.path.endsWith('_test.dart')) f.path.replaceAll(r'\', '/'),
    ];

void main(List<String> args) {
  final [share, count] = switch (args) { [_, _] => [for (final a in args) int.tryParse(a) ?? 0], _ => [0, 0] };
  if (share < 1 || share > count) {
    stderr.writeln('Usage: dart tool/test_share.dart <share> <shares>');
    exit(2);
  }
  final files = sharesOf(testFiles(), count)[share - 1];
  if (files.isEmpty) {
    stderr.writeln('No test files for share $share of $count');
    exit(1);
  }
  files.forEach(stdout.writeln);
}
