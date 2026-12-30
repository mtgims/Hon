import 'package:flutter_test/flutter_test.dart';

import '../tool/test_share.dart';

void main() {
  test('every test file is in exactly one share', () {
    final files = testFiles();
    expect(files, contains('test/test_share_test.dart'));
    expect(files, contains('test/integration/sync_test.dart'));
    for (final count in [1, 2, 4, 7]) {
      final shares = sharesOf(files, count);
      expect(shares, hasLength(count));
      expect(shares.expand((s) => s), unorderedEquals(files));
    }
  });

  test('the slow files are spread over the shares, whatever order the files come in', () {
    final audit = ['test/ui_audit/a_test.dart', 'test/ui_audit/b_test.dart'], quick = [for (var i = 0; i < 40; i++) 'test/q${i}_test.dart'];
    final shares = sharesOf([...quick, ...audit], 2);
    expect(shares[0], contains('test/ui_audit/a_test.dart'));
    expect(shares[1], contains('test/ui_audit/b_test.dart'));
    expect([for (final s in shares) s.length], [21, 21]);
    expect(sharesOf([...audit.reversed, ...quick.reversed], 2), shares);
  });
}
