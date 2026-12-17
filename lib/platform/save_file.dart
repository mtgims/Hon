import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _files = MethodChannel('hon/files');

/// Saves [text] where the user picks, in the system's save dialog, as [name]. Returns where it
/// went, to show them (a path on desktop; the folder and name on phones), or null if they
/// cancelled. Phones have no save dialog in file_selector: Android's document picker
/// (MainActivity.kt) and iOS's export sheet (AppDelegate.swift) stand in for it.
Future<String?> saveText(String name, String text, {String mime = 'application/json'}) async {
  if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
    return _files.invokeMethod<String>('save', {'name': name, 'mime': mime, 'bytes': utf8.encode(text)});
  }
  final loc = await getSaveLocation(suggestedName: name);
  if (loc == null) return null;
  await File(loc.path).writeAsString(text);
  return loc.path;
}
