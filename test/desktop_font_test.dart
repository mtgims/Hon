import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/links.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

Future<TextStyle> body(TargetPlatform platform, {String? desktop, String chosen = ''}) async {
  debugDefaultTargetPlatformOverride = platform;
  desktopFont = desktop;
  final d = await Directory.systemTemp.createTemp();
  addTearDown(() => d.deleteSync(recursive: true));
  app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  app.settings.set('theme.font', chosen);
  final style = buildTheme(Brightness.dark, desktop: true).textTheme.bodyMedium!;
  debugDefaultTargetPlatformOverride = null;
  desktopFont = null;
  return style;
}

void main() {
  test('the Linux runner passes the desktop font ahead of the links', () {
    final args = ['--hon-ui-font=Adwaita Sans', 'hon://repo?url=x'];
    expect(desktopFontIn(args), 'Adwaita Sans');
    expect(linksIn(args), ['hon://repo?url=x']);
    expect(desktopFontIn(['hon://repo?url=x']), isNull);
    expect(desktopFontIn(['--hon-ui-font=']), isNull);
  });

  test('on Linux text asks for the desktop font alone, or the one chosen in Appearance › Font', () async {
    final desktop = await body(TargetPlatform.linux, desktop: 'Adwaita Sans');
    expect(desktop.fontFamily, 'Adwaita Sans');
    expect(desktop.fontFamilyFallback, isEmpty);

    final chosen = await body(TargetPlatform.linux, desktop: 'Adwaita Sans', chosen: 'Inter');
    expect(chosen.fontFamily, 'Inter');
    expect(chosen.fontFamilyFallback, isEmpty);
  });

  test('other platforms keep their own fonts', () async {
    final windows = await body(TargetPlatform.windows, desktop: 'Adwaita Sans');
    expect(windows.fontFamily, 'Segoe UI');
    expect(windows.fontFamilyFallback, isNull);
  });
}
