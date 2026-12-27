import 'dart:async';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:qr/qr.dart';

/// A phone's camera, with [show] for what is in front of it. Answers as Android's does.
class FakeCamera extends CameraPlatform {
  /// What the system answers when Hon asks for the camera; null: allowed.
  String? refuses;

  /// Holds the answer back, as while the system is asking the user.
  Completer<void>? asking;
  var cameras = [const CameraDescription(name: '1', lensDirection: CameraLensDirection.front, sensorOrientation: 270), const CameraDescription(name: '0', lensDirection: CameraLensDirection.back, sensorOrientation: 90)];

  /// The cameras open now.
  final opened = <int, CameraDescription>{};
  MediaSettings? settings;
  var _last = 0;
  StreamController<CameraImageData>? _frames;
  final _ready = StreamController<CameraInitializedEvent>.broadcast();

  void show(CameraImageData picture) => _frames?.add(picture);

  @override
  Future<List<CameraDescription>> availableCameras() async => cameras;

  @override
  Future<int> createCameraWithSettings(CameraDescription cameraDescription, MediaSettings mediaSettings) async {
    await asking?.future;
    if (refuses != null) throw PlatformException(code: refuses!, message: 'Camera access permission was denied.');
    settings = mediaSettings;
    opened[++_last] = cameraDescription;
    return _last;
  }

  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async =>
      _ready.add(CameraInitializedEvent(cameraId, 1280, 720, ExposureMode.auto, true, FocusMode.auto, true));

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) => _ready.stream.where((e) => e.cameraId == cameraId);

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => StreamController<CameraErrorEvent>().stream;

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => StreamController<DeviceOrientationChangedEvent>().stream;

  @override
  bool supportsImageStreaming() => true;

  @override
  Stream<CameraImageData> onStreamedFrameAvailable(int cameraId, {CameraImageStreamOptions? options}) => (_frames = StreamController<CameraImageData>()).stream;

  @override
  Widget buildPreview(int cameraId) => const ColoredBox(color: Color(0xFF304050));

  @override
  Future<void> dispose(int cameraId) async => opened.remove(cameraId);
}

/// A 1280 × 720 picture of [text] as a QR code on grey, in rows padded to 1344 bytes as some
/// phones send them.
CameraImageData pictureOf(String? text) {
  const w = 1280, h = 720, stride = 1344, cell = 9;
  final luma = Uint8List(stride * h)..fillRange(0, stride * h, 120);
  for (var y = 0; y < h; y++) {
    luma.fillRange(y * stride + w, (y + 1) * stride, 255);
  }
  if (text != null) {
    final code = QrImage(QrCode(payload: QrPayload.fromString(text))), side = (code.moduleCount + 8) * cell, left = 700, top = 200;
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        final row = y ~/ cell - 4, col = x ~/ cell - 4, inside = row >= 0 && col >= 0 && row < code.moduleCount && col < code.moduleCount;
        luma[(top + y) * stride + left + x] = inside && code.isDark(row, col) ? 45 : 200;
      }
    }
  }
  return CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    width: w,
    height: h,
    planes: [CameraImagePlane(bytes: luma, bytesPerRow: stride, bytesPerPixel: 1)],
  );
}
