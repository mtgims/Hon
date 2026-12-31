import 'dart:io';

import 'package:test/test.dart';

void main() {
  test("an isolate's timer fires in its turn after another isolate drops its last one", () async {
    final r = await Process.run(Platform.resolvedExecutable, ['test/support/timers.dart']);
    expect(r.stderr, isEmpty);
    expect('${r.stdout}'.trim(), '[600, 800, 900, 2000]');
  });
}
