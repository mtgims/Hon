@DefaultAsset('package:qjs/src/bindings.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class QjsEngineRef extends Opaque {}

@Native<Pointer<Utf8> Function()>(symbol: 'qjs_version')
external Pointer<Utf8> qjsVersion();

@Native<Pointer<QjsEngineRef> Function(Int64, Int64)>(symbol: 'qjs_new')
external Pointer<QjsEngineRef> qjsNew(int memoryLimit, int stackSize);

@Native<Void Function(Pointer<QjsEngineRef>)>(symbol: 'qjs_free')
external void qjsFree(Pointer<QjsEngineRef> e);

@Native<Void Function(Pointer<QjsEngineRef>, Pointer<Int32>, Int32)>(symbol: 'qjs_use_stop_flag')
external void qjsUseStopFlag(Pointer<QjsEngineRef> e, Pointer<Int32> flag, int seen);

@Native<Void Function(Pointer<QjsEngineRef>, Int64)>(symbol: 'qjs_set_budget')
external void qjsSetBudget(Pointer<QjsEngineRef> e, int ms);

@Native<Void Function(Pointer<QjsEngineRef>)>(symbol: 'qjs_set_background')
external void qjsSetBackground(Pointer<QjsEngineRef> e);

@Native<Int32 Function(Pointer<QjsEngineRef>, Pointer<Utf8>, Int64, Pointer<Utf8>, Pointer<Pointer<Utf8>>, Pointer<Int64>)>(
    symbol: 'qjs_eval')
external int qjsEval(Pointer<QjsEngineRef> e, Pointer<Utf8> code, int len, Pointer<Utf8> filename,
    Pointer<Pointer<Utf8>> result, Pointer<Int64> resultLen);

@Native<Int32 Function(Pointer<QjsEngineRef>, Pointer<Utf8>, Pointer<Utf8>, Int64, Pointer<Pointer<Utf8>>, Pointer<Int64>)>(
    symbol: 'qjs_call')
external int qjsCall(Pointer<QjsEngineRef> e, Pointer<Utf8> name, Pointer<Utf8> argsJson, int argsLen,
    Pointer<Pointer<Utf8>> result, Pointer<Int64> resultLen);

@Native<
        Int32 Function(Pointer<QjsEngineRef>, Pointer<Utf8>, Pointer<Utf8>, Int64, Int32, Pointer<Uint8>, Int64,
            Pointer<Pointer<Utf8>>, Pointer<Int64>)>(
    symbol: 'qjs_call_raw')
external int qjsCallRaw(Pointer<QjsEngineRef> e, Pointer<Utf8> name, Pointer<Utf8> headJson, int headLen, int kind,
    Pointer<Uint8> data, int len, Pointer<Pointer<Utf8>> result, Pointer<Int64> resultLen);

@Native<Int32 Function(Pointer<QjsEngineRef>, Pointer<Pointer<Utf8>>, Pointer<Int64>)>(symbol: 'qjs_run_jobs')
external int qjsRunJobs(Pointer<QjsEngineRef> e, Pointer<Pointer<Utf8>> result, Pointer<Int64> resultLen);

@Native<Int32 Function(Pointer<QjsEngineRef>)>(symbol: 'qjs_jobs_pending')
external int qjsJobsPending(Pointer<QjsEngineRef> e);

@Native<Int32 Function(Pointer<QjsEngineRef>, Pointer<Pointer<Uint8>>, Pointer<Int64>)>(symbol: 'qjs_take_messages')
external int qjsTakeMessages(Pointer<QjsEngineRef> e, Pointer<Pointer<Uint8>> buf, Pointer<Int64> len);

@Native<Void Function(Pointer<Void>)>(symbol: 'qjs_free_buffer')
external void qjsFreeBuffer(Pointer<Void> p);

@Native<Int64 Function(Pointer<QjsEngineRef>)>(symbol: 'qjs_memory_used')
external int qjsMemoryUsed(Pointer<QjsEngineRef> e);

@Native<Void Function(Pointer<QjsEngineRef>)>(symbol: 'qjs_gc')
external void qjsGc(Pointer<QjsEngineRef> e);
