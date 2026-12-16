import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/navigation.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() => nav = Navigation());
  await testMain();
}
