// The phone's buttons reach Hon, pressed for real by tool/e2e.sh when a test prints "adb shell: …":
//   tool/e2e.sh --android integration_test/buttons_android_test.dart
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _volumeDown = 'input keyevent 25';

void _press(String command) => debugPrint('adb shell: $command');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('volume buttons reach Hon with nothing typed before, and after leaving it and coming back', (t) async {
    final keys = <LogicalKeyboardKey>[];
    Future<void> arrives(int n, String when) async {
      for (var i = 0; i < 100 && keys.length < n; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(keys, List.filled(n, LogicalKeyboardKey.audioVolumeDown), reason: when);
    }

    await t.pumpWidget(Focus(
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent) keys.add(e.logicalKey);
        return KeyEventResult.handled;
      },
      child: const SizedBox.expand(),
    ));
    await t.pump();

    // With touch in use Android gives nothing the focus by itself.
    _press('input tap 100 300');
    _press(_volumeDown);
    await arrives(1, 'at the start');

    _press('input keyevent 3; sleep 2; am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n io.reader.hon.e2e/io.reader.hon.MainActivity; sleep 2; $_volumeDown');
    await arrives(2, 'after coming back');
  });
}
