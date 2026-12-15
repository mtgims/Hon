import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:test/test.dart';

import '../hook/build.dart' as hook;

void main() {
  // Android's own decoder refuses AVIF pages taller than a video frame, so Hon needs ours there.
  test('builds the decoder for Android', () async {
    await testCodeBuildHook(
      mainMethod: hook.main,
      targetOS: OS.android,
      targetArchitecture: Architecture.arm64,
      targetAndroidNdkApi: 24,
      check: (input, output) {
        final assets = output.assets.code;
        expect(assets, hasLength(1));
        expect(assets.single.id, 'package:avif/src/bindings.dart');
        expect(assets.single.file?.path, endsWith('.so'));
      },
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  // Apple's ImageIO decoded some sites' AVIF pages wrong, so iOS uses ours too. Needs Xcode.
  test('builds the decoder for iOS', () async {
    await testCodeBuildHook(
      mainMethod: hook.main,
      targetOS: OS.iOS,
      targetArchitecture: Architecture.arm64,
      targetIOSSdk: IOSSdk.iPhoneOS,
      iOSDeploymentVersion: AppleVersion(15),
      check: (input, output) {
        final assets = output.assets.code;
        expect(assets, hasLength(1));
        expect(assets.single.id, 'package:avif/src/bindings.dart');
      },
    );
  }, skip: Platform.isMacOS ? false : 'needs Xcode', timeout: const Timeout(Duration(minutes: 5)));
}
