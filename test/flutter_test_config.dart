import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/nearby.dart';
import 'package:hon/ui/navigation.dart';

import 'support/fake_catalogue.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  App.testCatalogue = (_) => memoryCatalogue();
  Nearby.home = () async => const [];
  setUp(() => nav = Navigation());
  await testMain();
}
