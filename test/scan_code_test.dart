import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/qr_reader.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/sync_page.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_camera.dart';

const link = 'hon://link?code=12K2-YV8H-SFFT';

String? read(CameraImageData i) => readQr(i.planes.first.bytes, width: i.width, height: i.height, stride: i.planes.first.bytesPerRow);

void main() {
  group('reading a picture', () {
    test('finds the code anywhere in it, in padded rows', () => expect(read(pictureOf(link)), link));

    test('finds nothing in one without a code, or in noise', () {
      expect(read(pictureOf(null)), isNull);
      final r = Random(7), noise = Uint8List.fromList([for (var i = 0; i < 640 * 480; i++) r.nextInt(256)]);
      expect(readQr(noise, width: 640, height: 480, stride: 640), isNull);
    });

    test('finds it with the phone held at an angle, in uneven light and with a grainy camera', () {
      final from = pictureOf(link), stride = from.planes.first.bytesPerRow, bytes = from.planes.first.bytes, r = Random(3);
      for (final degrees in [90, 180, 270, 20]) {
        final a = degrees * pi / 180, out = Uint8List(900 * 900);
        for (var y = 0; y < 900; y++) {
          for (var x = 0; x < 900; x++) {
            final dx = x - 450, dy = y - 450, sx = (867 + dx * cos(a) + dy * sin(a)).round(), sy = (367 - dx * sin(a) + dy * cos(a)).round();
            final v = sx >= 0 && sy >= 0 && sx < 1280 && sy < 720 ? bytes[sy * stride + sx] : 120;
            out[y * 900 + x] = (v * (0.6 + 0.4 * x / 900) + r.nextInt(24) - 12).round().clamp(0, 255);
          }
        }
        expect(readQr(out, width: 900, height: 900, stride: 900), link, reason: '$degrees°');
      }
    });
  });

  group('the screen', () {
    late FakeCamera camera;

    Future<void> open(WidgetTester t, {void Function(FakeCamera)? set}) async {
      final was = CameraPlatform.instance;
      CameraPlatform.instance = camera = FakeCamera();
      addTearDown(() => CameraPlatform.instance = was);
      set?.call(camera);
      final dir = Directory.systemTemp.createTempSync('hon-scan');
      addTearDown(() => dir.deleteSync(recursive: true));
      app = (await t.runAsync(() => App.create(persist: false, dataDir: dir.path, libraryDir: '${dir.path}/Library', secrets: Secrets(null))))!;
      app.sync.connect = (_) => Completer<WebSocket>().future;
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => scanCode(c), child: const Text('go'))))));
      await t.tap(find.text('go'));
      await settle(t);
    }

    Future<void> see(WidgetTester t, String? text) async {
      camera.show(pictureOf(text));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
      await settle(t);
    }

    testWidgets('starts linking as soon as it sees a code, and lets the camera go', (t) async {
      await open(t);
      expect(camera.opened.values.single.lensDirection, CameraLensDirection.back);
      expect(camera.settings!.enableAudio, isFalse);
      await see(t, null);
      expect(find.byType(EnterCodeScreen), findsNothing);
      await see(t, link);
      expect(t.widget<EnterCodeScreen>(find.byType(EnterCodeScreen)).code.shown, '12K2-YV8H-SFFT');
      expect(find.byType(ScanCodeScreen), findsNothing);
      expect(camera.opened, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('says so when the code is someone else’s, and goes on looking', (t) async {
      await open(t);
      await see(t, 'https://example.com/menu');
      expect(find.text('That isn’t a code from Hon'), findsOneWidget);
      await see(t, link);
      expect(find.byType(EnterCodeScreen), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('without permission, the code can be typed instead', (t) async {
      await open(t, set: (c) => c.refuses = 'CameraAccessDenied');
      expect(find.textContaining('isn’t allowed to use the camera'), findsOneWidget);
      await t.tap(find.text('Enter a code…'));
      await settle(t);
      expect(find.byType(ScanCodeScreen), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('without a camera it says so', (t) async {
      await open(t, set: (c) => c.cameras = []);
      expect(find.text('This device has no camera'), findsOneWidget);
    });

    testWidgets('left while the system was asking, the camera doesn’t stay on', (t) async {
      final asking = Completer<void>();
      await open(t, set: (c) => c.asking = asking);
      t.state<NavigatorState>(find.byType(Navigator)).pop();
      await settle(t);
      asking.complete();
      await settle(t);
      expect(camera.opened, isEmpty);
    });

    testWidgets('the camera is off while Hon is in the background', (t) async {
      await open(t);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await settle(t);
      expect(camera.opened, isEmpty);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await settle(t);
      expect(camera.opened, hasLength(1));
      await see(t, link);
      expect(find.byType(EnterCodeScreen), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  });
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}
