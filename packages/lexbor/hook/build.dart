import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

String _triple(OS os, Architecture a, {bool simulator = false}) => switch ((os, a)) {
      (OS.linux, Architecture.x64) => 'x86_64-unknown-linux-gnu',
      (OS.linux, Architecture.arm64) => 'aarch64-unknown-linux-gnu',
      (OS.android, Architecture.arm64) => 'aarch64-linux-android',
      (OS.android, Architecture.arm) => 'armv7-linux-androideabi',
      (OS.android, Architecture.x64) => 'x86_64-linux-android',
      (OS.windows, Architecture.x64) => 'x86_64-pc-windows-msvc',
      (OS.windows, Architecture.arm64) => 'aarch64-pc-windows-msvc',
      (OS.macOS, Architecture.x64) => 'x86_64-apple-darwin',
      (OS.macOS, Architecture.arm64) => 'aarch64-apple-darwin',
      (OS.iOS, Architecture.arm64) => simulator ? 'aarch64-apple-ios-sim' : 'aarch64-apple-ios',
      (OS.iOS, Architecture.x64) => 'x86_64-apple-ios',
      _ => throw UnsupportedError('No Rust target for $os $a'),
    };

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final os = code.targetOS;
    final triple = _triple(os, code.targetArchitecture,
        simulator: os == OS.iOS && code.iOS.targetSdk == IOSSdk.iPhoneSimulator);
    final crate = input.packageRoot.resolve('native/');
    final target = input.outputDirectoryShared.resolve('cargo/');
    final env = <String, String>{'RUSTUP_TOOLCHAIN': 'stable', 'CARGO_TARGET_DIR': target.toFilePath()};
    if (os == OS.iOS) env['IPHONEOS_DEPLOYMENT_TARGET'] = '${code.iOS.deploymentVersion.major}.0';
    if (os == OS.macOS) env['MACOSX_DEPLOYMENT_TARGET'] = '${code.macOS.deploymentVersion.major}.0';
    if (os == OS.android) {
      // rustc links through a compiler driver, not the linker itself; the NDK's clang finds
      // its sysroot but needs the target and API level said.
      final clang = code.cCompiler!.compiler.toFilePath();
      final api = code.android.targetNdkApi;
      final wrapper = File.fromUri(input.outputDirectory.resolve('cc-$triple'))
        ..writeAsStringSync('#!/bin/sh\nexec "$clang" --target=$triple$api "\$@"\n');
      await Process.run('chmod', ['+x', wrapper.path]);
      env['CARGO_TARGET_${triple.toUpperCase().replaceAll('-', '_')}_LINKER'] = wrapper.path;
    }
    final r = await Process.run('cargo', ['build', '--release', '--lib', '--target', triple],
        workingDirectory: crate.toFilePath(), environment: env);
    if (r.exitCode != 0) throw StateError('cargo build failed:\n${r.stdout}\n${r.stderr}');
    final lib = switch (os) {
      OS.windows => 'hon_html.dll',
      OS.macOS || OS.iOS => 'libhon_html.dylib',
      _ => 'libhon_html.so',
    };
    output.assets.code.add(CodeAsset(
      package: input.packageName,
      name: 'src/bindings.dart',
      linkMode: DynamicLoadingBundled(),
      file: target.resolve('$triple/release/$lib'),
    ));
    output.dependencies.add(crate.resolve('src/lib.rs'));
    output.dependencies.add(crate.resolve('Cargo.toml'));
  });
}
