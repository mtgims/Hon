import 'dart:io';
import 'dart:async';
import 'dart:ui' show AppExitResponse, FramePhase, PointerDeviceKind;

import 'package:extension_engine/extension_engine.dart' show Awake, keepTimerWaiting;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'core/app.dart';
import 'core/l10n.dart';
import 'core/locale.dart';
import 'core/links.dart';
import 'core/change.dart';
import 'core/settings.dart' show Settings;
import 'core/telemetry.dart';
import 'extensions/checkup_run.dart';
import 'ui/about_screen.dart' show AppInfo;
import 'ui/kit/kit.dart';
import 'ui/extensions_screen.dart' show openLink;
import 'ui/first_start.dart';
import 'platform/binding.dart';
import 'platform/channels.dart';
import 'platform/cronet.dart' show platformTransport;
import 'platform/extension_home.dart';
import 'platform/folders.dart';
import 'platform/motion.dart';
import 'platform/shared_storage.dart';
import 'platform/telemetry_hooks.dart';
import 'platform/web_views.dart' show DesktopWeb;
import 'ui/web_login.dart';
import 'ui/tokens.dart';
import 'ui/start_failed.dart';
import 'ui/widgets.dart' show Watch, confirm;
import 'ui/navigation.dart';
import 'ui/page_keys.dart';

final _navigator = GlobalKey<NavigatorState>();

/// The desktop's interface font, which the Linux runner passes as `--hon-ui-font=<family>`;
/// Settings › Appearance › Font replaces it.
String? desktopFont;

/// hon:// links Hon was started with (Linux and Windows pass them as arguments).
var _launchLinks = const <String>[];

Future<void> main(List<String> args) async {
  _launchLinks = linksIn(args);
  desktopFont = desktopFontIn(args);
  HonBinding.ensureInitialized();
  keepTimerWaiting();
  // Startup in the log, from Hon's first line to its first frame: --dart-define=HON_STARTUP=true
  const startup = bool.fromEnvironment('HON_STARTUP');
  final since = Stopwatch()..start();
  void step(String what) => startup ? debugPrint('HONSTART ${since.elapsedMilliseconds} ms $what') : null;
  // Frame times in the log, for measuring on a phone: --dart-define=HON_FRAMES=true
  if (const bool.fromEnvironment('HON_FRAMES')) {
    SchedulerBinding.instance.addTimingsCallback((l) {
      for (final f in l) {
        debugPrint('HONFRAME build=${f.buildDuration.inMicroseconds} raster=${f.rasterDuration.inMicroseconds} at=${f.timestampInMicroseconds(FramePhase.vsyncStart)} semantics=${WidgetsBinding.instance.semanticsEnabled}');
      }
    });
  }
  await openHon(() => App.create(platformTransport: platformTransport, extensionHome: openExtensionHome, folders: systemFolders, storage: sharedStorage()),
      dataDir: () async => App.portableDir(Platform.resolvedExecutable) ?? (await systemFolders()).data, step: step);
}

/// Hon as [make] reads it, or why it couldn't start, on a page that tries again.
Future<void> openHon(Future<App> Function() make, {required Future<String> Function() dataDir, void Function(String what)? step}) async {
  App? made;
  try {
    await startHon(made = await make(), step: step);
  } on Object catch (e, st) {
    debugPrint('$e\n$st');
    await made?.history.db.close().then((_) {}, onError: (Object _) {});
    setLanguage('system', system: systemLanguage());
    final desktop = Platform.isLinux || Platform.isWindows || Platform.isMacOS;
    runApp(StartFailed(
      error: e,
      details: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}\n$e\n$st',
      folder: desktop ? await dataDir().then<String?>((d) => d, onError: (Object _) => null) : null,
      again: () => openHon(make, dataDir: dataDir, step: step),
    ));
  }
}

/// Hon from its files read to running, as [main] starts it; end-to-end tests give it an [App] on
/// a folder of their own.
Future<void> startHon(App made, {void Function(String what)? step}) async {
  const startup = bool.fromEnvironment('HON_STARTUP');
  final say = step ?? (_) {};
  app = made;
  say('loaded settings, history, library and extensions');
  if (Telemetry.on) {
    Telemetry.section = () => nav.current;
    await Telemetry.start((await adbFolder(app.settings.file!.parent))!);
    TelemetryHooks.start();
  }
  AndroidBackground.start(app.downloads, app.settings, app.shelf, check: app.checkUpdates, flush: app.flush, open: nav.go);
  DesktopWeb.dir = p.join(app.images.dir.parent.path, 'webview');
  // Checks open on top of wherever the user is.
  app.useWeb(DeviceWebPages(() => _navigator.currentContext));
  AppWindow.remember(app.settings);
  unawaited(systemDeviceName().then((n) => n == null || n.isEmpty ? null : app.sync.systemName = n));
  HonBinding.still = () => !Motion.on;
  runApp(const ReaderApp());
  if (startup) {
    unawaited(WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => say('first frame')));
    if (app.bringingIn.value) unawaited(app.broughtIn.then((_) => say('library and history brought in')));
  }
  // Android's scheduled check waits for this: before it, the library isn't read yet.
  unawaited(app.start().then((_) => AndroidBackground.ready()));
}

ColorScheme _neutral(ColorScheme s, Brightness b) => b == Brightness.dark
    ? s.copyWith(
        surface: const Color(0xFF16171A),
        surfaceContainerLowest: const Color(0xFF101114),
        surfaceContainerLow: const Color(0xFF1C1D21),
        surfaceContainer: const Color(0xFF212328),
        surfaceContainerHigh: const Color(0xFF282A30),
        surfaceContainerHighest: const Color(0xFF32353C),
        onSurface: const Color(0xFFECEDEF),
        onSurfaceVariant: const Color(0xFFB0B4BD),
        outline: const Color(0xFF6C717C),
        outlineVariant: const Color(0xFF383B43),
      )
    : s.copyWith(
        surface: const Color(0xFFF7F8FA),
        surfaceContainerLowest: const Color(0xFFFFFFFF),
        surfaceContainerLow: const Color(0xFFECEEF2),
        surfaceContainer: const Color(0xFFFFFFFF),
        surfaceContainerHigh: const Color(0xFFF0F2F5),
        surfaceContainerHighest: const Color(0xFFE2E5EA),
        onSurface: const Color(0xFF1A1C20),
        onSurfaceVariant: const Color(0xFF535965),
        outline: const Color(0xFF7B818D),
        outlineVariant: const Color(0xFFCFD3DA),
      );

/// The theme for these settings, the same object while they stay the same: a new one, even
/// equal, makes MaterialApp animate between themes for 200 ms, rebuilding every widget each frame.
ThemeData buildTheme(Brightness b, {required bool desktop, bool large = false, bool ios = false}) {
  final s = app.settings;
  if (!identical(s, _themesOf)) _themes.clear();
  _themesOf = s;
  return (_themes[(b, desktop, large, ios, Motion.on)] ??=
          Derived(() => _buildTheme(b, desktop: desktop, large: large, ios: ios), on: [s.part('theme.'), s.part('nav.')]))
      .value;
}

Settings? _themesOf;
final _themes = <(Brightness, bool, bool, bool, bool), Derived<ThemeData>>{};

ThemeData _buildTheme(Brightness b, {required bool desktop, bool large = false, bool ios = false}) {
  final s = app.settings;
  var c = ColorScheme.fromSeed(
    seedColor: Color(s.i('theme.seed')),
    brightness: b,
    dynamicSchemeVariant: DynamicSchemeVariant.values.byName(s.s('theme.variant')),
  );
  if (s.s('theme.surface') == 'neutral') {
    c = _neutral(c, b);
    // The user's accent rather than a pastel of it, while staying readable on dark surfaces.
    final accent = Color.lerp(Color(s.i('theme.seed')), Colors.white, .12)!;
    if (b == Brightness.dark && accent.computeLuminance() > .17) {
      c = c.copyWith(
          primary: accent,
          onPrimary: accent.computeLuminance() > .18 ? const Color(0xFF16171A) : Colors.white,
          primaryContainer: Color.alphaBlend(accent.withValues(alpha: .26), c.surfaceContainer),
          onPrimaryContainer: Colors.white);
    }
  }
  if (b == Brightness.dark && s.b('theme.black')) {
    c = c.copyWith(
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: const Color(0xFF0B0B0C),
        surfaceContainer: const Color(0xFF111113),
        surfaceContainerHigh: const Color(0xFF191A1C));
  }
  final chosen = s.s('theme.font').trim();
  // On Linux Flutter's text styles ask for Roboto and four more families in turn, and fontconfig
  // searches every installed font for each one missing, before the first frame. Ask for one
  // family that exists instead; characters it lacks still fall back one by one.
  final linux = defaultTargetPlatform == TargetPlatform.linux;
  final font = chosen.isNotEmpty ? chosen : linux ? desktopFont ?? '' : '';
  final compact = s.b('theme.density');
  final r = BorderRadius.circular(Radii.sm);
  final shape = RoundedRectangleBorder(borderRadius: r);
  final border = OutlineInputBorder(borderRadius: r, borderSide: BorderSide(color: c.outlineVariant));
  final touchBorder = OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.lg), borderSide: BorderSide.none);
  final btn = desktop
      ? ButtonStyle(
          shape: WidgetStatePropertyAll(shape),
          padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: compact ? 10 : 14, vertical: compact ? 6 : 10)),
          minimumSize: WidgetStatePropertyAll(Size(0, compact ? 30 : 36)),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        )
      : null;
  return ThemeData(
    colorScheme: c,
    fontFamily: font.isEmpty ? null : font,
    fontFamilyFallback: linux && font.isNotEmpty ? const [] : null,
    // Inputs and dropdowns use these; 16 px looks oversized on desktop. Tablets and iOS get
    // Apple's sizes (17 pt body), read at arm's length.
    textTheme: large
        ? const TextTheme(
            headlineMedium: TextStyle(fontSize: 32, letterSpacing: 0),
            headlineSmall: TextStyle(fontSize: 26, letterSpacing: 0),
            titleLarge: TextStyle(fontSize: 22, letterSpacing: 0),
            titleMedium: TextStyle(fontSize: 17, letterSpacing: 0, fontWeight: FontWeight.w600),
            titleSmall: TextStyle(fontSize: 15, letterSpacing: 0, fontWeight: FontWeight.w600),
            bodyLarge: TextStyle(fontSize: 17, letterSpacing: 0),
            bodyMedium: TextStyle(fontSize: 15, letterSpacing: 0),
            bodySmall: TextStyle(fontSize: 13, letterSpacing: 0),
            labelLarge: TextStyle(fontSize: 15, letterSpacing: 0),
            labelMedium: TextStyle(fontSize: 13, letterSpacing: 0),
            labelSmall: TextStyle(fontSize: 11.5, letterSpacing: 0))
        : desktop
        ? const TextTheme(
            bodyLarge: TextStyle(fontSize: 14, letterSpacing: .1),
            bodyMedium: TextStyle(fontSize: 14, letterSpacing: .1),
            bodySmall: TextStyle(fontSize: 12.5, letterSpacing: .1),
            titleMedium: TextStyle(fontSize: 14.5, letterSpacing: .1),
            titleSmall: TextStyle(fontSize: 14.5, letterSpacing: 0),
            labelLarge: TextStyle(fontSize: 13.5, letterSpacing: .1))
        : null,
    scaffoldBackgroundColor: c.surface,
    // iOS: switches, back chevron, transitions and text fields follow the platform.
    platform: ios ? TargetPlatform.iOS : null,
    splashFactory: desktop || ios ? NoSplash.splashFactory : null,
    hoverColor: c.onSurface.withValues(alpha: .07),
    focusColor: c.primary.withValues(alpha: .18),
    visualDensity: compact ? VisualDensity.compact : desktop ? const VisualDensity(horizontal: -1, vertical: -1) : VisualDensity.standard,
    dividerTheme: DividerThemeData(color: c.outlineVariant, thickness: 1, space: 1),
    pageTransitionsTheme: PageTransitionsTheme(builders: {
      for (final p in TargetPlatform.values)
        p: PopupAwareTransitions(!Motion.on || desktop
            ? const _NoTransition()
            // Android's predictive back shrinks the page under the finger; without it, the same
            // transition it falls back to when not swiping.
            : p == TargetPlatform.android && !s.b('theme.predictiveBack')
                ? const FadeForwardsPageTransitionsBuilder()
                : const PageTransitionsTheme().builders[p] ?? const ZoomPageTransitionsBuilder()),
    }),
    appBarTheme: desktop
        ? null
        : AppBarTheme(
            backgroundColor: c.surface,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            // Flutter's own goes by the bar's color, and takes a clear bar for a black one.
            systemOverlayStyle: _systemBars(b),
            titleTextStyle: TextStyle(fontFamily: font.isEmpty ? null : font, color: c.onSurface, fontSize: 20, fontWeight: FontWeight.w700),
          ),
    navigationBarTheme: desktop
        ? null
        : NavigationBarThemeData(
            backgroundColor: c.surfaceContainerLow,
            elevation: 0,
            height: s.b('nav.labels') ? (compact ? 58 : 66) : (compact ? 48 : 54),
            iconTheme: WidgetStateProperty.resolveWith((st) => IconThemeData(size: 23, color: !st.contains(WidgetState.selected) ? c.onSurfaceVariant : s.b('nav.accent') ? c.onPrimaryContainer : c.onSurface)),
            indicatorColor: s.b('nav.accent') ? c.primaryContainer : c.surfaceContainerHighest,
            labelTextStyle: WidgetStateProperty.resolveWith((st) => TextStyle(
                fontFamily: font.isEmpty ? null : font,
                fontSize: 11.5,
                fontWeight: st.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
                color: st.contains(WidgetState.selected) ? c.onSurface : c.onSurfaceVariant)),
          ),
    navigationRailTheme: desktop || s.b('nav.accent')
        ? null
        : NavigationRailThemeData(indicatorColor: c.surfaceContainerHighest, selectedIconTheme: IconThemeData(color: c.onSurface)),
    bottomSheetTheme: desktop
        ? null
        : BottomSheetThemeData(
            backgroundColor: c.surfaceContainerLow,
            surfaceTintColor: Colors.transparent,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
          ),
    tabBarTheme: desktop
        ? TabBarThemeData(overlayColor: tabPress(c, pressed: true), splashBorderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sm)))
        : ios
            // Apple's scrolling tabs: the chosen one in a grey capsule, no underline or rule.
            ? TabBarThemeData(
                dividerColor: Colors.transparent,
                indicatorSize: TabBarIndicatorSize.tab,
                indicator: CapsuleIndicator(c.onSurface.withValues(alpha: .1)),
                labelColor: c.onSurface,
                unselectedLabelColor: c.onSurfaceVariant,
                labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                unselectedLabelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              )
            : TabBarThemeData(
                dividerColor: c.outlineVariant.withValues(alpha: .6),
                labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                splashFactory: PillPress(c.primary.withValues(alpha: .16)),
                overlayColor: tabPress(c),
                splashBorderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sm)),
              ),
    inputDecorationTheme: desktop
        ? InputDecorationTheme(
            isDense: true,
            filled: true,
            fillColor: c.surfaceContainerHigh,
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: compact ? 8 : 11),
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(borderSide: BorderSide(color: c.primary, width: 2)),
            hintStyle: TextStyle(color: c.onSurfaceVariant),
            prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 34),
            suffixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
          )
        : InputDecorationTheme(
            filled: true,
            fillColor: c.surfaceContainerHigh,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: compact ? 10 : 14),
            border: touchBorder,
            enabledBorder: touchBorder,
            focusedBorder: touchBorder.copyWith(borderSide: BorderSide(color: c.primary, width: 1.5)),
            hintStyle: TextStyle(color: c.onSurfaceVariant, fontSize: 15),
          ),
    filledButtonTheme: FilledButtonThemeData(style: btn),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: btn?.copyWith(side: WidgetStatePropertyAll(BorderSide(color: c.outline)), foregroundColor: WidgetStatePropertyAll(c.onSurface))),
    textButtonTheme: TextButtonThemeData(style: btn),
    iconButtonTheme: IconButtonThemeData(
        style: desktop ? IconButton.styleFrom(shape: shape, minimumSize: const Size(34, 34), padding: const EdgeInsets.all(7), tapTargetSize: MaterialTapTargetSize.shrinkWrap) : null),
    segmentedButtonTheme: SegmentedButtonThemeData(style: desktop ? ButtonStyle(shape: WidgetStatePropertyAll(shape)) : null),
    chipTheme: ChipThemeData(
      // A checkmark widens the chip and reflows the row under the pointer; the fill is enough.
      showCheckmark: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm), side: BorderSide(color: c.outlineVariant)),
      labelPadding: desktop ? const EdgeInsets.symmetric(horizontal: 6) : null,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(ios ? 28 : 12), side: BorderSide(color: c.outlineVariant)),
    ),
    snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        width: desktop ? 460 : null,
        backgroundColor: desktop ? null : c.surfaceContainerHighest,
        contentTextStyle: desktop ? null : TextStyle(color: c.onSurface, fontSize: 14),
        actionTextColor: desktop ? null : c.primary,
        shape: shape),
    tooltipTheme: const TooltipThemeData(waitDuration: Delays.tooltip),
    sliderTheme: desktop
        ? const SliderThemeData(trackHeight: 4, thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7), overlayShape: RoundSliderOverlayShape(overlayRadius: 14))
        : null,
    scrollbarTheme: desktop
        ? ScrollbarThemeData(
            thumbVisibility: WidgetStatePropertyAll(s.s('theme.scrollbars') == 'always'),
            thickness: const WidgetStatePropertyAll(9),
            radius: const Radius.circular(Radii.xs),
            thumbColor: WidgetStateProperty.resolveWith((st) => c.onSurface.withValues(
                alpha: st.contains(WidgetState.hovered) || st.contains(WidgetState.dragged) ? .5 : .24)),
          )
        : null,
  );
}

class _NoScrollbars extends MaterialScrollBehavior {
  const _NoScrollbars();
  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) => child;
}

class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();
  // Otherwise the old screen stays up, dead, for the whole animation.
  @override
  Duration get transitionDuration => Duration.zero;
  @override
  Duration get reverseTransitionDuration => Duration.zero;
  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, Widget child) =>
      child;
}

class ReaderApp extends StatefulWidget {
  const ReaderApp({super.key});
  @override
  State<ReaderApp> createState() => _ReaderAppState();
}

class _ReaderAppState extends State<ReaderApp> with WidgetsBindingObserver {
  late final AppLifecycleListener _life;
  final _languagePart = app.settings.part('ui.language');

  @override
  void initState() {
    super.initState();
    setLanguage(app.settings.s('ui.language'), system: systemLanguage());
    _languagePart.addListener(_language);
    WidgetsBinding.instance.addObserver(this);
    _motion();
    unawaited(listenForMotion((reduced) {
      _systemReduces = reduced;
      if (mounted) _motion();
    }));
    // Automated checkups (tool/device_checkup.sh in the extensions repo): at start, and when the
    // Android activity is started with `--ez checkup true`. Neither waits for a frame, so it runs
    // with the screen off too.
    listenForCheckups(_checkup);
    unawaited(_checkup());
    // hon:// links (lib/core/links.dart): Linux and Windows pass them as arguments, the others
    // over a channel.
    _launchLinks.forEach(_openLink);
    unawaited(listenForLinks(_openLink));
    _life = AppLifecycleListener(
      onHide: () {
        unawaited(app.leave());
        app.sync.away();
      },
      onResume: () {
        app.sync.back();
        AndroidBackground.inFront();
      },
      onExitRequested: () async {
        await app.flush();
        if (!await _mayQuit()) return AppExitResponse.cancel;
        if (app.library.deletions.pending) await app.leave();
        await Awake.within(app.sync.now(), const Duration(seconds: 3), onTimeout: () {});
        // Once: the banner says what couldn't be saved, and quitting again quits.
        if (app.unsaved && !_quitHeld) {
          _quitHeld = true;
          return AppExitResponse.cancel;
        }
        return AppExitResponse.exit;
      },
    );
  }

  bool _quitHeld = false, _asking = false, _quits = false;

  /// Asks, when downloads would be cut short.
  Future<bool> _mayQuit() async {
    final n = app.downloads.going, c = _navigator.currentContext;
    if (_quits || n == 0 || c == null || !app.settings.b('dl.askQuit')) return true;
    if (_asking) return false;
    _asking = true;
    _quits = await confirm(c, plural(n, "1 download isn't finished", "{n} downloads aren't finished"),
        app.settings.b('dl.autoResume') ? tr('They go on when Hon opens again.') : tr('They stay paused until you resume them.'),
        ok: tr('Quit'), cancel: tr('Keep downloading'));
    _asking = false;
    return _quits;
  }

  void _openLink(String link) {
    final c = _navigator.currentContext;
    // The first start's questions come first.
    if (c == null || nav.current.isEmpty) return WidgetsBinding.instance.addPostFrameCallback((_) => _openLink(link));
    unawaited(openLink(c, link));
  }

  Future<void> _checkup() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final dir = await adbFolder(app.settings.file?.parent);
    if (dir != null) await runCheckupRequest(dir, extensions: app.extensions, net: app.net, hon: (await AppInfo.get()).version);
  }

  bool _systemReduces = false;

  void _motion() {
    final f = WidgetsBinding.instance.platformDispatcher.accessibilityFeatures;
    Motion.reduced.value = _systemReduces || f.disableAnimations || f.reduceMotion;
  }

  @override
  void didChangeAccessibilityFeatures() => _motion();

  @override
  void didChangeLocales(List<Locale>? locales) => _language();

  @override
  void dispose() {
    _languagePart.removeListener(_language);
    WidgetsBinding.instance.removeObserver(this);
    _life.dispose();
    super.dispose();
  }

  // Texts come from tr(), which no widget depends on: a new language rebuilds them all.
  void _language() {
    final was = language;
    setLanguage(app.settings.s('ui.language'), system: systemLanguage());
    if (language == was || !mounted) return;
    void all(Element e) => e
      ..markNeedsBuild()
      ..visitChildren(all);
    (context as Element).visitChildren(all);
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [for (final k in const ['theme.', 'nav.', 'ui.layout', 'ui.style']) app.settings.part(k), Motion.reduced],
        builder: (context, _) {
          final d = isDesktop(context);
          final ios = iosStyle(context);
          final large = !d && (ios || MediaQuery.sizeOf(context).shortestSide >= 600);
          return MaterialApp(
            title: 'Hon',
            locale: locale,
            supportedLocales: const [Locale('en'), Locale('es'), Locale('es', '419'), Locale('es', 'ES')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            debugShowCheckedModeBanner: false,
            scrollBehavior: app.settings.s('theme.scrollbars') == 'off' ? const _NoScrollbars() : null,
            themeMode: ThemeMode.values.byName(app.settings.s('theme.mode')),
            theme: buildTheme(Brightness.light, desktop: d, large: large, ios: ios),
            darkTheme: buildTheme(Brightness.dark, desktop: d, large: large, ios: ios),
            themeAnimationDuration: Motion.of(kThemeAnimationDuration),
            builder: (c, child) => _SystemBars(
              child: MediaQuery(
                data: MediaQuery.of(c).copyWith(
                    disableAnimations: !Motion.on,
                    textScaler: TextScaler.linear(MediaQuery.textScalerOf(c).scale(1) * app.settings.d('theme.textScale'))),
                child: UiScale(app.settings.d('theme.uiScale'), child: PageKeys(child: Actions(actions: _tapOutside, child: child!))),
              ),
            ),
            navigatorKey: _navigator,
            navigatorObservers: [nav.popups, if (Telemetry.on) TelemetryHooks.pagesFor('root')],
            home: const FirstStart(),
          );
        },
      );
}

/// Draws the whole app [scale] times bigger or smaller: the app lays out on a screen that
/// many times smaller or larger, and pictures still decode for the real pixels.
class UiScale extends StatelessWidget {
  final double scale;
  final Widget child;
  const UiScale(this.scale, {super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final k = scale.clamp(.5, 2.0); // as uiScale (tokens.dart)
    if (k == 1) return child;
    final m = MediaQuery.of(context);
    final size = m.size / k;
    return MediaQuery(
      data: m.copyWith(
        size: size,
        devicePixelRatio: m.devicePixelRatio * k,
        padding: m.padding / k,
        viewPadding: m.viewPadding / k,
        viewInsets: m.viewInsets / k,
        systemGestureInsets: m.systemGestureInsets / k,
      ),
      child: ClipRect(
        child: Transform.scale(
          scale: k,
          alignment: Alignment.topLeft,
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: size.width,
            maxWidth: size.width,
            minHeight: size.height,
            maxHeight: size.height,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Flutter keeps a text field focused after a touch outside it, so the keyboard couldn't be
/// dismissed. A tap outside unfocuses now; a scroll doesn't.
Offset? _touchedAt;
final _tapOutside = <Type, Action<Intent>>{
  EditableTextTapOutsideIntent: CallbackAction<EditableTextTapOutsideIntent>(onInvoke: (i) {
    final e = i.pointerDownEvent;
    _touchedAt = e.kind == PointerDeviceKind.touch ? e.position : null;
    if (e.kind != PointerDeviceKind.touch) i.focusNode.unfocus();
    return null;
  }),
  EditableTextTapUpOutsideIntent: CallbackAction<EditableTextTapUpOutsideIntent>(onInvoke: (i) {
    final at = _touchedAt;
    _touchedAt = null;
    if (at != null && app.settings.b('ui.tapOutside') && (i.pointerUpEvent.position - at).distance < kTouchSlop) i.focusNode.unfocus();
    return null;
  }),
};

/// Transparent system bars, their icons standing out on a page of [page]'s brightness.
SystemUiOverlayStyle _systemBars(Brightness page) {
  final icons = page == Brightness.dark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarBrightness: page, // iOS's way to say it
    statusBarIconBrightness: icons,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: icons,
    systemNavigationBarContrastEnforced: false,
  );
}

/// [_systemBars] under every page: MaterialApp asks for a black navigation bar each time it
/// builds, and the style found at the screen's bottom after a frame wins. Android 14 and older
/// draw behind the bars from MainActivity.onCreate.
class _SystemBars extends StatelessWidget {
  final Widget child;
  const _SystemBars({required this.child});
  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(value: _systemBars(Theme.of(context).brightness), child: child);
}
