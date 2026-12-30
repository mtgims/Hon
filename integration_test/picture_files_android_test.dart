// The file a decoded picture reaches Flutter through, under Android's own rules for apps:
//   tool/e2e.sh --android integration_test/picture_files_android_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/images.dart';
import 'package:integration_test/integration_test.dart';

// packages/avif/test/images/red_lossless.avif
const _red = 'AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAETAAAAJQAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAJQAAABcAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEAAgAAgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAAALW1kYXQSAAoJOBUkswgIEASAMhYQAACyhCKq7eZfynD/VUy7OftfIEMH';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android lets Flutter open the file a picture was decoded into', (t) async {
    final codec = await decodeImageBuffer(await imageBuffer(base64Decode(_red)));
    final image = (await codec.getNextFrame()).image;
    expect((await image.toByteData())!.getUint32(0), 0xff0000ff);
    expect(avifViaFile, isTrue, reason: 'pixels were copied on the UI thread instead');
  });
}
