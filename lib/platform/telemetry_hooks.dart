import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../core/telemetry.dart';

/// Hon Test's telemetry ([Telemetry]) from Flutter: slow frames, touches, errors, memory, and
/// the page on top.
class TelemetryHooks {
  static void start() {
    if (!Telemetry.recording) return;
    _frames();
    _touches();
    _errors();
    Timer.periodic(const Duration(seconds: 5), (_) => _snapshot());
    AppLifecycleListener(onStateChange: (s) {
      Telemetry.log('life', {'state': s.name});
      if (s == AppLifecycleState.paused) Telemetry.flush();
    });
  }

  static void _frames() {
    final builds = <int>[], rasters = <int>[];
    var second = Telemetry.us;
    SchedulerBinding.instance.addTimingsCallback((l) {
      for (final f in l) {
        final b = f.buildDuration.inMicroseconds, r = f.rasterDuration.inMicroseconds, total = f.totalSpan.inMicroseconds;
        builds.add(b);
        rasters.add(r);
        if (b > 16000 || r > 16000 || total > 33000) {
          Telemetry.log('frame', {'build': b ~/ 1000, 'raster': r ~/ 1000, 'total': total ~/ 1000, 'screen': Telemetry.screen, 'action': Telemetry.action, 'running': Telemetry.running()});
        }
      }
      if (Telemetry.us - second >= 1000000 && builds.isNotEmpty) {
        int at(List<int> x, double q) => (x..sort())[((x.length - 1) * q).round()] ~/ 1000;
        Telemetry.log('frames', {'n': builds.length, 'build50': at(builds, .5), 'build95': at(builds, .95), 'buildMax': at(builds, 1), 'raster95': at(rasters, .95), 'rasterMax': at(rasters, 1), 'screen': Telemetry.screen});
        builds.clear();
        rasters.clear();
        second = Telemetry.us;
      }
    });
  }

  /// What was touched: the text under the finger, and how far a drag went.
  static void _touches() {
    final down = <int, Offset>{};
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerDownEvent) {
        down[e.pointer] = e.position;
        Telemetry.action = 'tap ${_under(e.position, e.viewId)}';
      } else if (e is PointerUpEvent || e is PointerCancelEvent) {
        final from = down.remove(e.pointer);
        if (from == null) return;
        final d = e.position - from;
        if (d.distance > 20) Telemetry.action = 'drag ${d.dy.abs() > d.dx.abs() ? (d.dy < 0 ? 'up' : 'down') : (d.dx < 0 ? 'left' : 'right')} ${d.distance.round()}px on ${Telemetry.screen.isEmpty ? '?' : Telemetry.screen}';
        Telemetry.log('touch', {'what': Telemetry.action});
      } else if (e is PointerScrollEvent) {
        Telemetry.action = 'wheel ${e.scrollDelta.dy.round()}';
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
      Telemetry.log('error', {'what': d.exceptionAsString().split('\n').first, 'screen': Telemetry.screen, 'stack': '${d.stack}'.split('\n').take(12).join('\n')});
      flutter?.call(d);
    };
    final platform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, s) {
      Telemetry.log('error', {'what': '$e'.split('\n').first, 'screen': Telemetry.screen, 'stack': '$s'.split('\n').take(12).join('\n')});
      return platform?.call(e, s) ?? false;
    };
  }

  /// Threads come from the computer (adb): reading 800 threads' names here took a tenth of the
  /// UI thread, and an isolate to do it stalled it 70 ms every time.
  static void _snapshot() {
    final images = PaintingBinding.instance.imageCache;
    Telemetry.log('mem', {
      'rssMB': ProcessInfo.currentRss >> 20,
      'maxRssMB': ProcessInfo.maxRss >> 20,
      'imagesMB': images.currentSizeBytes >> 20,
      'images': images.currentSize,
      'liveImages': images.liveImageCount,
      'screen': Telemetry.screen,
    });
  }

  /// One per navigator: the app's and each section's.
  static NavigatorObserver pagesFor(Object key) => _pages[key] ??= _Pages();
  static final _pages = <Object, NavigatorObserver>{};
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
