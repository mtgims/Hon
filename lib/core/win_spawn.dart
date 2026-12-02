import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// Starts a console program with a hidden console of its own, not tied to
/// this process. dart:io's detached mode gives it no console at all, and
/// PowerShell's console host quits at once without one.
void spawnHidden(String program, List<String> args, {String? workingDirectory}) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final create = k32.lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Void>, Pointer<Void>, Int32, Uint32, Pointer<Void>,
          Pointer<Utf16>, Pointer<_StartupInfo>, Pointer<_ProcessInfo>),
      int Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Void>, Pointer<Void>, int, int, Pointer<Void>, Pointer<Utf16>,
          Pointer<_StartupInfo>, Pointer<_ProcessInfo>)>('CreateProcessW');
  final close = k32.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('CloseHandle');
  final lastError = k32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  const noWindow = 0x08000000, newGroup = 0x00000200, breakaway = 0x01000000;
  return using((arena) {
    final line = [program, ...args].map(quoteWindowsArg).join(' ').toNativeUtf16(allocator: arena);
    final cwd = workingDirectory?.toNativeUtf16(allocator: arena) ?? nullptr;
    final si = arena<_StartupInfo>()..ref.cb = sizeOf<_StartupInfo>();
    final pi = arena<_ProcessInfo>();
    // Breaking away keeps the helper alive when the app runs inside a job
    // that is closed with it; not every job allows that.
    var ok = create(nullptr, line, nullptr, nullptr, 0, noWindow | newGroup | breakaway, nullptr, cwd, si, pi);
    if (ok == 0) ok = create(nullptr, line, nullptr, nullptr, 0, noWindow | newGroup, nullptr, cwd, si, pi);
    if (ok == 0) throw WindowsSpawnException(lastError());
    close(pi.ref.hProcess);
    close(pi.ref.hThread);
  });
}

class WindowsSpawnException implements Exception {
  final int code;
  WindowsSpawnException(this.code);
  @override
  String toString() => 'CreateProcess failed with Windows error $code';
}

/// Quotes one argument the way CommandLineToArgvW reads it back.
String quoteWindowsArg(String a) {
  if (a.isNotEmpty && !a.contains(RegExp(r'[\s"]'))) return a;
  final b = StringBuffer('"');
  var slashes = 0;
  for (final c in a.split('')) {
    if (c == r'\') {
      slashes++;
      continue;
    }
    b.write(r'\' * (c == '"' ? slashes * 2 + 1 : slashes));
    slashes = 0;
    b.write(c);
  }
  b
    ..write(r'\' * (slashes * 2))
    ..write('"');
  return b.toString();
}

final class _StartupInfo extends Struct {
  @Uint32()
  external int cb;
  external Pointer<Utf16> lpReserved;
  external Pointer<Utf16> lpDesktop;
  external Pointer<Utf16> lpTitle;
  @Uint32()
  external int dwX;
  @Uint32()
  external int dwY;
  @Uint32()
  external int dwXSize;
  @Uint32()
  external int dwYSize;
  @Uint32()
  external int dwXCountChars;
  @Uint32()
  external int dwYCountChars;
  @Uint32()
  external int dwFillAttribute;
  @Uint32()
  external int dwFlags;
  @Uint16()
  external int wShowWindow;
  @Uint16()
  external int cbReserved2;
  external Pointer<Uint8> lpReserved2;
  external Pointer<Void> hStdInput;
  external Pointer<Void> hStdOutput;
  external Pointer<Void> hStdError;
}

final class _ProcessInfo extends Struct {
  external Pointer<Void> hProcess;
  external Pointer<Void> hThread;
  @Uint32()
  external int dwProcessId;
  @Uint32()
  external int dwThreadId;
}
