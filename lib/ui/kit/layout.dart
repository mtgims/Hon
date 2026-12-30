part of 'kit.dart';

bool isDesktop(BuildContext c) => onDesktop;

bool get onDesktop => switch (app.settings.s('ui.layout')) {
      'desktop' => true,
      'touch' => false,
      _ => defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS,
    };

bool iosStyle(BuildContext c) =>
    !isDesktop(c) &&
    switch (app.settings.s('ui.style')) {
      'ios' => true,
      'material' => false,
      _ => defaultTargetPlatform == TargetPlatform.iOS,
    };

/// Where a column narrower than its page sits: beside the sidebar on desktop, centered on touch.
Alignment columnAlign(BuildContext c) => isDesktop(c) ? Alignment.topLeft : Alignment.topCenter;

/// Around a page of settings; on computers its rows start where the page's title does.
EdgeInsets settingsPadding(BuildContext c) => isDesktop(c) ? const EdgeInsets.fromLTRB(24, 20, 24, 24) : const EdgeInsets.all(16);

bool isTablet(BuildContext c) => !isDesktop(c) && MediaQuery.sizeOf(c).shortestSide >= 600;

/// Two columns on touch when there's room, unless turned off.
bool touchColumns(BuildContext c, double width, {double min = 700}) =>
    !isDesktop(c) && app.settings.b('ui.columns') && width >= min;

String keyName(LogicalKeyboardKey k) => k.keyLabel == ' ' ? 'Space' : k.keyLabel;

final _modifiers = {
  LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight, LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight, LogicalKeyboardKey.altGraph,
};

bool isModifier(LogicalKeyboardKey k) => _modifiers.contains(k);

/// `Ctrl+Shift+B`, `F5`, `D`: the same in every language, as the settings keep it. Shown by
/// [chordLabel].
String chordOf(KeyEvent e) {
  final h = HardwareKeyboard.instance;
  return [
    if (h.isControlPressed) 'Ctrl',
    if (h.isAltPressed) 'Alt',
    if (h.isMetaPressed) 'Super',
    if (h.isShiftPressed) 'Shift',
    keyName(e.logicalKey),
  ].join('+');
}

/// A chord in the user's language.
String chordLabel(String chord) {
  final words = {'Ctrl': tr('Ctrl'), 'Alt': tr('Alt'), 'Super': tr('Super'), 'Shift': tr('Shift')};
  final held = <String>[];
  var key = chord;
  for (final MapEntry(key: w, value: shown) in words.entries) {
    if (!key.startsWith('$w+')) continue;
    held.add(shown);
    key = key.substring(w.length + 1);
  }
  return [...held, key == 'Space' ? tr('Space') : key].join('+');
}

bool get typingInField =>
    FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;

/// Window controls from the runner; no-ops where it has none.
class AppWindow {
  static const _c = MethodChannel('hon/window');
  static Future<bool> isFullscreen() async {
    try {
      return await _c.invokeMethod<bool>('isFullscreen') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> setFullscreen(bool on) async {
    try {
      await _c.invokeMethod<void>('setFullscreen', on);
    } on MissingPluginException {
      return;
    }
  }

  static Future<void> keepAwake(bool on) async {
    try {
      await _c.invokeMethod<void>('keepAwake', on);
    } on MissingPluginException {
      return;
    }
  }

  /// The room Android's own bars take when shown, in physical pixels, also while they're hidden;
  /// null elsewhere.
  static Future<EdgeInsets?> barRoom() async {
    try {
      final r = await _c.invokeListMethod<int>('barRoom');
      return r == null ? null : EdgeInsets.fromLTRB(r[0] + .0, r[1] + .0, r[2] + .0, r[3] + .0);
    } on MissingPluginException {
      return null;
    }
  }

  /// Gives the window the size it was left with, before it shows, and keeps the one the user gives
  /// it from then on. macOS does both by itself.
  static void remember(Settings settings) {
    if (defaultTargetPlatform != TargetPlatform.linux && defaultTargetPlatform != TargetPlatform.windows) return;
    _c.setMethodCallHandler((call) async {
      if (call.method != 'placed') return;
      final a = call.arguments as Map, last = settings.window;
      final maximized = a['maximized'] == true;
      // Maximized, it keeps the size it goes back to.
      settings.window = (
        width: maximized ? last?.width ?? 0 : (a['width'] as num).toDouble(),
        height: maximized ? last?.height ?? 0 : (a['height'] as num).toDouble(),
        maximized: maximized,
      );
    });
    final at = settings.window;
    if (at == null) return;
    unawaited(_c.invokeMethod<void>('place', {'width': at.width.round(), 'height': at.height.round(), 'maximized': at.maximized}).catchError(
        (Object _) {}, // The window keeps its usual size.
        test: (e) => e is MissingPluginException));
  }

  static Future<void> toggle() async => setFullscreen(!await isFullscreen());
}

class Palette {
  final ColorScheme s;
  Palette(BuildContext c) : s = Theme.of(c).colorScheme;
  Color get sidebar => s.surfaceContainerLow;
  Color get page => s.surface;
  Color get card => s.surfaceContainer;
  Color get raised => s.surfaceContainerHighest;
  Color get border => s.outlineVariant;
  Color get muted => s.onSurfaceVariant;

  /// What's done with, on a [card]: as dim as text there can be and stay readable.
  Color get done => Color.alphaBlend(muted.withValues(alpha: s.brightness == Brightness.dark ? .65 : .82), card);
  BorderSide get side => app.settings.b('theme.borders') ? BorderSide(color: border) : BorderSide.none;
}
