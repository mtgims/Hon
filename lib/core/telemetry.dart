import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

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

  static Future<void> start(Directory dir) async {
    if (!on) return;
    final d = Directory('${dir.path}/telemetry')..createSync(recursive: true);
    final name = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    _out = File('${d.path}/$name.jsonl');
    log('start', {'build': const String.fromEnvironment('HON_COMMIT'), 'os': Platform.operatingSystemVersion, 'cpus': Platform.numberOfProcessors});
    Timer.periodic(const Duration(seconds: 2), (_) => _flush());
    _watchdog();
    _frames();
    _touches();
    _errors();
    Timer.periodic(const Duration(seconds: 5), (_) => _snapshot());
    AppLifecycleListener(onStateChange: (s) {
      log('life', {'state': s.name});
      if (s == AppLifecycleState.paused) _flush();
    });
  }

  /// Never throws: recording must not break what it records (a failed write once stopped
  /// "Install all").
  static void log(String type, [Map<String, Object?> data = const {}]) {
    if (_out == null) return;
    try {
      _buffer.writeln(jsonEncode({'t': DateTime.now().millisecondsSinceEpoch, 'us': _us, 'type': type, 'sec': section(), ...data}));
    } catch (_) {}
  }

  /// One append at a time, in order.
  static void _flush() {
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

  static List<String> _running() => [for (final (n, a, s) in _open.values) '$n${a['src'] != null ? ' ${a['src']}' : ''} ${((_us - s) / 1000).round()}ms'];

  /// The UI thread was busy: a 10 ms timer came late.
  static void _watchdog() {
    var last = _us;
    Timer.periodic(const Duration(milliseconds: 10), (_) {
      final now = _us, late = (now - last) / 1000 - 10;
      last = now;
      if (late >= 40) log('stall', {'ms': late.round(), 'screen': screen, 'action': action, 'running': _running()});
    });
  }

  static void _frames() {
    final builds = <int>[], rasters = <int>[];
    var second = _us;
    SchedulerBinding.instance.addTimingsCallback((l) {
      for (final f in l) {
        final b = f.buildDuration.inMicroseconds, r = f.rasterDuration.inMicroseconds, total = f.totalSpan.inMicroseconds;
        builds.add(b);
        rasters.add(r);
        if (b > 16000 || r > 16000 || total > 33000) {
          log('frame', {'build': b ~/ 1000, 'raster': r ~/ 1000, 'total': total ~/ 1000, 'screen': screen, 'action': action, 'running': _running()});
        }
      }
      if (_us - second >= 1000000 && builds.isNotEmpty) {
        int at(List<int> x, double q) => (x..sort())[((x.length - 1) * q).round()] ~/ 1000;
        log('frames', {'n': builds.length, 'build50': at(builds, .5), 'build95': at(builds, .95), 'buildMax': at(builds, 1), 'raster95': at(rasters, .95), 'rasterMax': at(rasters, 1), 'screen': screen});
        builds.clear();
        rasters.clear();
        second = _us;
      }
    });
  }

  /// What was touched: the text under the finger, and how far a drag went.
  static void _touches() {
    final down = <int, Offset>{};
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerDownEvent) {
        down[e.pointer] = e.position;
        action = 'tap ${_under(e.position, e.viewId)}';
      } else if (e is PointerUpEvent || e is PointerCancelEvent) {
        final from = down.remove(e.pointer);
        if (from == null) return;
        final d = e.position - from;
        if (d.distance > 20) action = 'drag ${d.dy.abs() > d.dx.abs() ? (d.dy < 0 ? 'up' : 'down') : (d.dx < 0 ? 'left' : 'right')} ${d.distance.round()}px on ${screen.isEmpty ? '?' : screen}';
        log('touch', {'what': action});
      } else if (e is PointerScrollEvent) {
        action = 'wheel ${e.scrollDelta.dy.round()}';
      }
    });
  }

  static String _under(Offset at, int view) {
    final r = HitTestResult();
    WidgetsBinding.instance.hitTestInView(r, at, view);
    for (final e in r.path) {
      final t = e.target;
      if (t is RenderParagraph) return '"${t.text.toPlainText().replaceAll('\n', ' ').characters.take(40)}"';
    }
    return '(${at.dx.round()},${at.dy.round()})';
  }

  static void _errors() {
    final flutter = FlutterError.onError;
    FlutterError.onError = (d) {
      log('error', {'what': d.exceptionAsString().split('\n').first, 'screen': screen, 'stack': '${d.stack}'.split('\n').take(12).join('\n')});
      flutter?.call(d);
    };
    final platform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, s) {
      log('error', {'what': '$e'.split('\n').first, 'screen': screen, 'stack': '$s'.split('\n').take(12).join('\n')});
      return platform?.call(e, s) ?? false;
    };
  }

  /// Threads come from the computer (adb): reading 800 threads' names here took a tenth of the
  /// UI thread, and an isolate to do it stalled it 70 ms every time.
  static void _snapshot() {
    final images = PaintingBinding.instance.imageCache;
    log('mem', {
      'rssMB': ProcessInfo.currentRss >> 20,
      'maxRssMB': ProcessInfo.maxRss >> 20,
      'imagesMB': images.currentSizeBytes >> 20,
      'images': images.currentSize,
      'liveImages': images.liveImageCount,
      'screen': screen,
    });
  }

  /// One per navigator: the app's and each section's.
  static NavigatorObserver pagesFor(Object key) => _pages[key] ??= _Pages();
  static final _pages = <Object, NavigatorObserver>{};

  /// The shell section in front.
  static String Function() section = () => '';
}

/// Names the page on top: its Pane's title, else its main widget's type.
class _Pages extends NavigatorObserver {
  void _top(Route<dynamic>? r) {
    if (r == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = r is ModalRoute ? r.subtreeContext : null;
      String? name;
      void visit(Element e, int depth) {
        if (name != null || depth > 60) return;
        final w = e.widget, type = w.runtimeType.toString();
        if (RegExp(r'(Page|Screen|Pane|Reader|Viewer|Results|Shell)$').hasMatch(type) && !type.startsWith('_')) {
          name = type;
          return;
        }
        e.visitChildren((c) => visit(c, depth + 1));
      }

      if (ctx is Element) visit(ctx, 0);
      Telemetry.screen = name ?? r.settings.name ?? r.runtimeType.toString();
      Telemetry.log('screen', {'name': Telemetry.screen});
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _top(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _top(previousRoute);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _top(newRoute);
}
