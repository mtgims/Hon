import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'work.dart';

/// One at a time: drawing one takes several times its size for a moment, and a list scrolled fast
/// brings dozens at once.
@visibleForTesting
final drawing = Pool(1);

/// [codec]'s picture without the smaller versions Flutter makes of everything it decodes: on
/// Android they double the graphics memory of one that's drawn at about its own size. A picture
/// drawn into an image of its own has none. What moves is left as it is.
ui.Codec withoutSmaller(ui.Codec codec) => codec.frameCount == 1 ? _Plain(codec) : codec;

class _Plain implements ui.Codec {
  _Plain(this._codec);
  final ui.Codec _codec;

  @override
  int get frameCount => 1;
  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final frame = await _codec.getNextFrame(), from = frame.image;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImage(from, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    try {
      final image = await drawing.run(() => picture.toImage(from.width, from.height));
      from.dispose();
      return _Frame(image, frame.duration);
    } on Exception {
      // The graphics chip had no room or couldn't draw just then; the decoded one will do.
      return frame;
    } finally {
      picture.dispose();
    }
  }

  @override
  void dispose() => _codec.dispose();
}

class _Frame implements ui.FrameInfo {
  _Frame(this.image, this.duration);
  @override
  final ui.Image image;
  @override
  final Duration duration;
}
