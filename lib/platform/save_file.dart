import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _files = MethodChannel('hon/files');

/// Saves [bytes] where the user picks, in the system's save dialog, as [name]. Returns where it
/// went, to show them (a path on desktop; the folder and name on phones), or null if they
/// cancelled. Phones have no save dialog in file_selector: Android's document picker
/// (MainActivity.kt) and iOS's export sheet (AppDelegate.swift) stand in for it.
Future<String?> saveBytes(String name, Uint8List bytes, {required String mime}) async {
  if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
    return _files.invokeMethod<String>('save', {'name': name, 'mime': mime, 'bytes': bytes});
  }
  final loc = await getSaveLocation(suggestedName: name);
  if (loc == null) return null;
  await File(loc.path).writeAsBytes(bytes);
  return loc.path;
}

/// Whether the system has a sheet to send a file to another app ([shareBytes]).
bool get canShare => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

/// Offers [bytes], as a file named [name], in the system's share sheet (ShareFile.kt,
/// AppDelegate.swift).
Future<void> shareBytes(String name, Uint8List bytes, {required String mime}) => _files.invokeMethod<void>('share', {'name': name, 'mime': mime, 'bytes': bytes});

/// [saveBytes], for text.
Future<String?> saveText(String name, String text, {String mime = 'application/json'}) => saveBytes(name, utf8.encode(text), mime: mime);
