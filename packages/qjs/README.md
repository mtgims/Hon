# qjs

QuickJS-ng for Dart, compiled from the vendored source by a build hook on every platform
(no prebuilt binaries). Made for running untrusted extension code:

- **Time budget.** Each slice of work (an eval, a call, or a round of promise jobs) gets a
  limit, and regex matching is interrupted too.
- **Stop switch.** A counter any isolate can raise; the script stops within one poll, and a
  stop is never lost, even one that comes while the engine restarts.
- **Memory limit** and **native stack limit.** Running out of either is an error, not a crash.
  The memory limit is kept by our own allocator, so running out is always reported as such
  and counts the same on every platform.
- **No OS access.** There is no file, process, network or timer API. The host decides what
  scripts can do.

```dart
final w = await JsWorker.spawn(code, host: (op, args) async => ...);
final results = await w.call('extension.search', ['query', 1]);
w.stop();          // interrupt now; the engine restarts with the same code
await w.dispose();
```

Inside the script, `await __qjs.op(name, args)` asks the host, and `__qjs.log(...)` writes to
the host's log. `JsEngine` is the synchronous, single-isolate layer underneath.

A host op that answers with a `String` or `Uint8List` hands it to the script as a string or an
array of numbers without going through JSON, and `JsJsonText(text)` is parsed once inside the
engine (text that isn't JSON rejects with the code it carries). Anything else is sent as JSON.

When a slice runs out of time or memory, or is stopped, the worker throws the engine away
and loads the code into a fresh one, because the old engine may hold promises that will
never settle. Calls in flight fail with `JsException`. Ordinary script errors keep the
engine as it is.

QuickJS-ng is MIT licensed (`third_party/quickjs-ng/LICENSE`). See
`third_party/quickjs-ng/VERSION` for the pinned release, our patches to it, and how to
update it.
