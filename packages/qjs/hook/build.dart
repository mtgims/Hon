import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // Flutter also runs hooks for data assets only.
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    await CBuilder.library(
      name: 'qjs',
      assetName: 'src/bindings.dart',
      sources: ['src/qjs_shim.c', 'third_party/quickjs-ng/quickjs-amalgam.c'],
      includes: ['third_party/quickjs-ng'],
      std: os == OS.windows ? null : 'c11',
      defines: {
        if (os == OS.linux || os == OS.android) '_GNU_SOURCE': null,
        if (os == OS.windows) ...{'WIN32_LEAN_AND_MEAN': null, '_CRT_SECURE_NO_WARNINGS': null},
      },
      // QuickJS-ng relies on C11 atomics; MSVC only has them behind a flag.
      flags: [
        if (os == OS.windows) ...['/std:c11', '/experimental:c11atomics'] else ...['-w', '-fvisibility=hidden'],
      ],
      libraries: [if (os == OS.linux || os == OS.android) 'm'],
    ).run(
      input: input,
      output: output,
      logger: Logger('')
        ..level = Level.WARNING
        ..onRecord.listen((r) => stderr.writeln(r.message)),
    );
  });
}
