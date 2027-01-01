// What Hon frees goes back to the system (linux/runner/memory.cc), in the real app:
//   tool/e2e.sh integration_test/memory_linux_test.dart
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _mb = 1 << 20;

/// In MB, as the system counts it.
int _inUse() {
  final line = File('/proc/self/status').readAsLinesSync().firstWhere((l) => l.startsWith('RssAnon:'));
  return int.parse(line.split(RegExp(r'\s+'))[1]) >> 10;
}

Pointer<Uint8> _filled(int size) {
  final p = malloc<Uint8>(size);
  p.asTypedList(size).fillRange(0, size, 1);
  return p;
}

/// [count] blocks of [size], each followed by one of [kept] bytes that stays, so that glibc can't give
/// the heap's end back by itself. `full` is what's in use with all of them.
({int full, void Function() free}) _take(int count, int size, {required int kept}) {
  final blocks = <Pointer<Uint8>>[], between = <Pointer<Uint8>>[];
  for (var i = 0; i < count; i++) {
    blocks.add(_filled(size));
    between.add(_filled(kept));
  }
  addTearDown(() => between.forEach(malloc.free));
  return (full: _inUse(), free: () => blocks.forEach(malloc.free));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('large blocks go back at once, also after one of 30 MB was freed', (t) async {
    malloc.free(_filled(30 * _mb));
    final before = _inUse(), taken = _take(150, 2 * _mb, kept: 100 << 10);
    expect(taken.full - before, greaterThan(280));
    taken.free();
    expect(_inUse() - before, lessThan(40));
  }, skip: !Platform.isLinux);

  testWidgets('small blocks go back once Hon is quiet', (t) async {
    final before = _inUse(), taken = _take(3000, 100 << 10, kept: 1000);
    expect(taken.full - before, greaterThan(280));
    taken.free();
    var left = _inUse() - before;
    for (var i = 0; i < 60 && left >= 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      left = _inUse() - before;
    }
    expect(left, lessThan(40));
  }, skip: !Platform.isLinux);
}
