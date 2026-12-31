import 'dart:async';

/// Call once on an isolate that uses timers and lives on: it then always has one waiting.
///
/// Dart keeps the next timer of every isolate in one queue. Dropping an isolate's last timer
/// can leave another isolate's behind a later one, so it fires late, by seconds at worst
/// (https://github.com/dart-lang/sdk/issues/65320). The isolate has to be ended by
/// [Isolate.exit] or from outside, as this keeps it alive.
void keepTimerWaiting() => Timer.periodic(const Duration(hours: 1), (_) {});
