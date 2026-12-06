import 'dart:async';
import 'dart:ui' show AppExitResponse, PointerDeviceKind;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'core/app.dart';
import 'ui/desktop.dart';
import 'ui/shell.dart';
import 'ui/web_login.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  app = await App.create();
  runApp(const ReaderApp());
  unawaited(app.start());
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

ThemeData buildTheme(Brightness b, {required bool desktop, bool large = false, bool ios = false}) {
  final s = app.settings;
  var c = ColorScheme.fromSeed(
    seedColor: Color(s.i('theme.seed')),
    brightness: b,
    dynamicSchemeVariant: DynamicSchemeVariant.values.byName(s.s('theme.variant')),
  );
  if (s.s('theme.surface') == 'neutral') {
    c = _neutral(c, b);
    // Use the accent the user picked, not a pastel of it, while it stays
    // readable on the dark surfaces.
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
  final font = s.s('theme.font').trim();
  final compact = s.b('theme.density');
  final r = BorderRadius.circular(8);
  final shape = RoundedRectangleBorder(borderRadius: r);
  final border = OutlineInputBorder(borderRadius: r, borderSide: BorderSide(color: c.outlineVariant));
  final touchBorder = OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none);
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
    // Inputs and dropdowns read these roles; 16 px looks oversized on desktop.
    // Tablets and iOS: Apple's text sizes (17 pt body), read at arm's length.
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
    // iOS: switches, back chevron, page transitions and text fields follow the platform.
    platform: ios ? TargetPlatform.iOS : null,
    splashFactory: desktop || ios ? NoSplash.splashFactory : null,
    hoverColor: c.onSurface.withValues(alpha: .07),
    focusColor: c.primary.withValues(alpha: .18),
    visualDensity: compact ? VisualDensity.compact : desktop ? const VisualDensity(horizontal: -1, vertical: -1) : VisualDensity.standard,
    dividerTheme: DividerThemeData(color: c.outlineVariant, thickness: 1, space: 1),
    pageTransitionsTheme: PageTransitionsTheme(builders: {
      for (final p in TargetPlatform.values)
        p: PopupAwareTransitions(s.b('theme.animations') && !desktop
            ? const PageTransitionsTheme().builders[p] ?? const ZoomPageTransitionsBuilder()
            : const _NoTransition()),
    }),
    appBarTheme: desktop
        ? null
        : AppBarTheme(
            backgroundColor: c.surface,
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            titleTextStyle: TextStyle(fontFamily: font.isEmpty ? null : font, color: c.onSurface, fontSize: 20, fontWeight: FontWeight.w700),
          ),
    navigationBarTheme: desktop
        ? null
        : NavigationBarThemeData(
            backgroundColor: c.surfaceContainerLow,
            elevation: 0,
            height: s.b('nav.labels') ? (compact ? 58 : 66) : (compact ? 48 : 54),
            iconTheme: WidgetStateProperty.resolveWith((st) => IconThemeData(size: 23, color: st.contains(WidgetState.selected) ? c.onPrimaryContainer : c.onSurfaceVariant)),
            indicatorColor: c.primaryContainer,
            labelTextStyle: WidgetStateProperty.resolveWith((st) => TextStyle(
                fontFamily: font.isEmpty ? null : font,
                fontSize: 11.5,
                fontWeight: st.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
                color: st.contains(WidgetState.selected) ? c.onSurface : c.onSurfaceVariant)),
          ),
    bottomSheetTheme: desktop
        ? null
        : BottomSheetThemeData(
            backgroundColor: c.surfaceContainerLow,
            surfaceTintColor: Colors.transparent,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
          ),
    tabBarTheme: desktop ? null : TabBarThemeData(dividerColor: c.outlineVariant.withValues(alpha: .6), labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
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
      // A checkmark widens the chip and reflows the row under the pointer; the fill shows it.
      showCheckmark: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: c.outlineVariant)),
      labelPadding: desktop ? const EdgeInsets.symmetric(horizontal: 6) : null,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surfaceContainerHigh,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: r, side: BorderSide(color: c.outlineVariant)),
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
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 450)),
    sliderTheme: desktop
        ? const SliderThemeData(trackHeight: 4, thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7), overlayShape: RoundSliderOverlayShape(overlayRadius: 14))
        : null,
    scrollbarTheme: desktop
        ? ScrollbarThemeData(
            thumbVisibility: const WidgetStatePropertyAll(true),
            thickness: const WidgetStatePropertyAll(9),
            radius: const Radius.circular(5),
            thumbColor: WidgetStateProperty.resolveWith((st) => c.onSurface.withValues(
                alpha: st.contains(WidgetState.hovered) || st.contains(WidgetState.dragged) ? .5 : .24)),
          )
        : null,
  );
}

class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();
  // Otherwise the old screen stays up, dead, for the length of the animation.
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

class _ReaderAppState extends State<ReaderApp> {
  late final AppLifecycleListener _life;
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    desktopWebDir = p.join(app.images.dir.parent.path, 'webview');
    // Extensions ask for browser checks from wherever the user is; the page opens on top.
    desktopWebDir = p.join(app.images.dir.parent.path, 'webview');
    // Extensions ask for browser checks from wherever the user is; the page opens on top.
    // On Linux and Windows the web engine may turn out to be missing, so this is asked each time.
    app.extensions.browserCheck = (name, url, cookies) async {
      await checkDesktopWeb();
      if (!webLoginAvailable) {
        throw StateError("${url.host} asks to check the browser first, and Hon can't show it here${desktopWebMissing == null ? '' : ': $desktopWebMissing'}. "
            "Or open the site in your browser and paste its cookies on the extension's page");
      }
      final c = _navigator.currentContext;
      if (c == null || !c.mounted) throw StateError('${url.host} asks to check the browser first, and Hon is not showing a window');
      return browserCheck(c, name: name, url: url, cookies: cookies);
    };
    app.extensions.browserRun = (run, cookie) async {
      await checkDesktopWeb();
      if (!webLoginAvailable) {
        throw StateError('${run.url.host} needs a web page to run in${desktopWebMissing == null ? ', and Hon has none on this device' : ': $desktopWebMissing'}');
      }
      return browserRun(run, cookie: cookie);
    };
    _life = AppLifecycleListener(
      onHide: () => app.flush(),
      onExitRequested: () async {
        await app.flush();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) {
          final d = isDesktop(context);
          final ios = iosStyle(context);
          final large = !d && (ios || MediaQuery.sizeOf(context).shortestSide >= 600);
          return MaterialApp(
            title: 'Hon',
            debugShowCheckedModeBanner: false,
            themeMode: ThemeMode.values.byName(app.settings.s('theme.mode')),
            theme: buildTheme(Brightness.light, desktop: d, large: large, ios: ios),
            darkTheme: buildTheme(Brightness.dark, desktop: d, large: large, ios: ios),
            themeAnimationDuration: app.settings.b('theme.animations') ? kThemeAnimationDuration : Duration.zero,
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(MediaQuery.textScalerOf(c).scale(1) * app.settings.d('theme.textScale'))),
              child: Actions(actions: _tapOutside, child: child!),
            ),
            navigatorKey: _navigator,
            navigatorObservers: [rootPopups],
            home: const _SystemBars(child: Shell()),
          );
        },
      );
}

/// Flutter keeps a text box focused after a touch outside it, so the keyboard
/// could not be put away. A tap outside now lets go; a scroll doesn't.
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

/// Draws behind transparent system bars, with icons readable on the theme.
class _SystemBars extends StatelessWidget {
  final Widget child;
  const _SystemBars({required this.child});
  @override
  Widget build(BuildContext context) {
    final icons = Theme.of(context).brightness == Brightness.dark ? Brightness.light : Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: icons,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: icons,
        systemNavigationBarContrastEnforced: false,
      ),
      child: child,
    );
  }
}
