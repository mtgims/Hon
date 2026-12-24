import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The system's folders for Hon's files (`SystemFolders` in lib/core/app.dart).
Future<({String data, String cache, String documents, String inbox})> systemFolders() async => (
      data: (await getApplicationSupportDirectory()).path,
      cache: (await getApplicationCacheDirectory()).path,
      documents: (Platform.isAndroid
              ? await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory()
              : await getApplicationDocumentsDirectory())
          .path,
      // On the storage the library is on, so what's picked can be moved there instead of copied.
      inbox: p.join(
          ((Platform.isAndroid ? (await getExternalCacheDirectories())?.firstOrNull : null) ?? await getApplicationCacheDirectory()).path, 'import'),
    );

/// Where automated checkups and Hon Test's telemetry go: on Android the app's folder under
/// Android/data, which adb can write to; elsewhere [beside].
Future<Directory?> adbFolder(Directory? beside) async => Platform.isAndroid ? await getExternalStorageDirectory() : beside;
