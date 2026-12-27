import 'dart:async';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:extension_engine/extension_engine.dart' show Awake;
import 'package:flutter/foundation.dart';

import '../core/qr_reader.dart';

export 'package:camera/camera.dart' show CameraController, CameraPreview;

enum CameraProblem { denied, missing, failed }

/// The camera, reading QR codes until it's closed. Pictures stay in memory.
class CodeCamera extends ChangeNotifier {
  CodeCamera(this.onText);

  /// Each text read, the same one again while it's in view.
  final void Function(String) onText;

  static bool get supported => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  /// What to draw with, once it's open.
  CameraController? get controller => _controller;
  CameraController? _controller;

  CameraProblem? get problem => _problem;
  CameraProblem? _problem;

  // Goes up with every open and close: whoever waited meanwhile lets go of what they got.
  var _turn = 0;
  var _reading = false;

  Future<void> open() async {
    final turn = ++_turn;
    _problem = null;
    CameraController? c;
    try {
      final all = await Awake.within(availableCameras(), const Duration(seconds: 10), onTimeout: () => throw TimeoutException('cameras'));
      if (turn != _turn) return;
      final back = all.where((d) => d.lensDirection == CameraLensDirection.back).firstOrNull ?? all.firstOrNull;
      if (back == null) return _fail(CameraProblem.missing);
      c = CameraController(back, ResolutionPreset.high, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      // No limit: the system may be asking the user for the camera.
      await c.initialize();
      if (turn == _turn) await c.startImageStream((i) => _read(i, turn));
      if (turn != _turn) return await c.dispose();
      _controller = c;
      notifyListeners();
    } on Exception catch (e) {
      unawaited(c?.dispose());
      if (turn == _turn) _fail(e is CameraException && e.code.startsWith('CameraAccess') ? CameraProblem.denied : CameraProblem.failed);
    }
  }

  void _fail(CameraProblem p) {
    _problem = p;
    notifyListeners();
  }

  Future<void> close() async {
    _turn++;
    final c = _controller;
    _controller = null;
    if (c == null) return;
    notifyListeners();
    await c.dispose();
  }

  Future<void> _read(CameraImage i, int turn) async {
    if (_reading || turn != _turn) return;
    _reading = true;
    try {
      final p = i.planes.first;
      final text = await _readAway(p.bytes, i.width, i.height, p.bytesPerRow);
      if (text != null && turn == _turn) onText(text);
    } finally {
      _reading = false;
    }
  }

  @override
  void dispose() {
    _turn++;
    unawaited(_controller?.dispose());
    _controller = null;
    super.dispose();
  }
}

Future<String?> _readAway(Uint8List luma, int width, int height, int stride) =>
    Isolate.run(() => readQr(luma, width: width, height: height, stride: stride));
