import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The system's folders for Hon's files (`SystemFolders` in lib/core/app.dart).
Future<({String data, String cache, String documents})> systemFolders() async => (
      data: (await getApplicationSupportDirectory()).path,
      cache: (await getApplicationCacheDirectory()).path,
      documents: (Platform.isAndroid
              ? await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory()
              : await getApplicationDocumentsDirectory())
          .path,
    );

/// Where automated checkups and Hon Test's telemetry go: on Android the app's folder under
/// Android/data, which adb can write to; elsewhere [beside].
Future<Directory?> adbFolder(Directory? beside) async => Platform.isAndroid ? await getExternalStorageDirectory() : beside;
