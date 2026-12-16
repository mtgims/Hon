import 'dart:async';
import 'dart:io';
import 'dart:convert';

/// Hon Test only (--dart-define=HON_TELEMETRY=true, tool/test_apk.sh): where and why it lags,
/// as JSON lines in the app's own folder, pulled over USB by tool/telemetry.sh. Nothing is
/// sent anywhere, and release builds leave all of this out.
class Telemetry {
  static const on = bool.fromEnvironment('HON_TELEMETRY');

  static File? _out;
  static final _buffer = StringBuffer();
  static Future<void> _writing = Future.value();
  static final _clock = Stopwatch()..start();
  static final _open = <int, (String, Map<String, Object?>, int)>{};
  static var _next = 0;

  /// The page on top and the last thing touched, for every record.
  static String screen = '', action = '';

  static int get _us => _clock.elapsedMicroseconds;
  static int get us => _us;

  static Future<void> start(Directory dir) async {
    if (!on) return;
    final d = Directory('${dir.path}/telemetry')..createSync(recursive: true);
    final name = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    _out = File('${d.path}/$name.jsonl');
    log('start', {'build': const String.fromEnvironment('HON_COMMIT'), 'os': Platform.operatingSystemVersion, 'cpus': Platform.numberOfProcessors});
    Timer.periodic(const Duration(seconds: 2), (_) => flush());
    _watchdog();
  }

  /// Recording: [start] found its folder.
  static bool get recording => _out != null;

  /// Never throws: recording must not break what it records (a failed write once stopped
  /// "Install all").
  static void log(String type, [Map<String, Object?> data = const {}]) {
    if (_out == null) return;
    try {
      _buffer.writeln(jsonEncode({'t': DateTime.now().millisecondsSinceEpoch, 'us': _us, 'type': type, 'sec': section(), ...data}));
    } catch (_) {}
  }

  /// One append at a time, in order.
  static void flush() {
    final out = _out;
    if (out == null || _buffer.isEmpty) return;
    final text = _buffer.toString();
    _buffer.clear();
    _writing = _writing.then((_) => out.writeAsString(text, mode: FileMode.append)).then((_) {}, onError: (_) {});
  }

  /// Runs [f], recording how long it took and keeping it in the list of what was running
  /// when something stalled.
  static Future<T> span<T>(String name, Future<T> Function() f, [Map<String, Object?> attrs = const {}]) async {
    if (_out == null) return f();
    final id = _next++, start = _us;
    _open[id] = (name, attrs, start);
    Object? failed;
    try {
      return await f();
    } catch (e) {
      failed = e;
      rethrow;
    } finally {
      _open.remove(id);
      log('span', {'name': name, 'ms': (_us - start) / 1000, ...attrs, if (failed != null) 'error': '$failed'.split('\n').first});
    }
  }

  /// Synchronous work on the UI thread, recorded when it takes 2 ms or more.
  static T time<T>(String name, T Function() f, [Map<String, Object?> Function()? attrs]) {
    if (_out == null) return f();
    final start = _us;
    final r = f();
    final ms = (_us - start) / 1000;
    if (ms >= 2) log('sync', {'name': name, 'ms': ms, ...?attrs?.call()});
    return r;
  }

  /// What [span] has open, for a record of what was running when something lagged.
  static List<String> running() => [for (final (n, a, s) in _open.values) '$n${a['src'] != null ? ' ${a['src']}' : ''} ${((_us - s) / 1000).round()}ms'];

  /// The UI thread was busy: a 10 ms timer came late.
  static void _watchdog() {
    var last = _us;
    Timer.periodic(const Duration(milliseconds: 10), (_) {
      final now = _us, late = (now - last) / 1000 - 10;
      last = now;
      if (late >= 40) log('stall', {'ms': late.round(), 'screen': screen, 'action': action, 'running': running()});
    });
  }

  /// The shell section in front.
  static String Function() section = () => '';
}
