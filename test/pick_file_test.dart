import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/platform/pick_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const files = MethodChannel('hon/files');
  late Directory phone;

  // As PickFiles.kt answers: the path of the copy it made in "to", or of the file itself when Hon
  // may use all files; null when the user backs out.
  void answers(Object? Function(Map<Object?, Object?> asked) answer) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(files, (c) async => c.method == 'pick' ? answer(c.arguments as Map) : null);

  setUp(() async {
    phone = await Directory.systemTemp.createTemp('hon-phone');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(files, null);
    await phone.delete(recursive: true);
  });

  test("on Android one file comes from Hon's own reader, whole, and its copy is cleared", () async {
    late String to;
    answers((asked) {
      expect((asked['one'], asked['max']), (true, 100));
      to = asked['to'] as String;
      final copy = File('$to/a.tachibk')..writeAsBytesSync([1, 2, 3]);
      return {'paths': [copy.path], 'skipped': <String>[]};
    });
    expect(await pickFile(maxBytes: 100), [1, 2, 3]);
    expect(Directory(to).existsSync(), isFalse);
  });

  test("a file read where it is stays there", () async {
    final own = File('${phone.path}/mine.json')..writeAsStringSync('{}');
    answers((_) => {'paths': [own.path], 'skipped': <String>[]});
    expect(await pickFile(), [123, 125]);
    expect(own.existsSync(), isTrue);
  });

  test('backing out is no file; one too large, or unreadable, says so', () async {
    answers((_) => null);
    expect(await pickFile(), isNull);
    answers((_) => throw PlatformException(code: 'tooLarge'));
    await expectLater(pickFile(), throwsFormatException);
    answers((_) => throw PlatformException(code: 'failed', message: "Can't open a.json"));
    await expectLater(pickFile(), throwsA(isA<FileSystemException>()));
  });
}
