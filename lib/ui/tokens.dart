import 'package:material_ui/material_ui.dart';

import '../core/app.dart';

// Hon's scales for corners, motion and the text of rows. Screens take these instead of
// numbers of their own, so the same kind of thing looks and moves the same everywhere;
// test/ui_style_test.dart keeps it that way.

/// Hon's own mark, as in docs/logo.
abstract final class MarkColors {
  static const cover = Color(0xFFE0436B);
  static const page = Color(0xFFF28AA5);
}

/// Corner radii, smallest to largest.
abstract final class Radii {
  /// Badges, progress bars, scrollbars.
  static const xs = 4.0;

  /// Buttons, fields and menus on desktop, chips, thumbnails, swatches.
  static const sm = 8.0;

  /// Cards and sections, dialogs on desktop, bars' items.
  static const md = 12.0;

  /// Touch fields and big buttons, popovers and their tiles.
  static const lg = 16.0;

  /// Sheets, panels and search pills.
  static const xl = 24.0;

  /// iOS grouped lists (sections).
  static const group = 26.0;

  /// iOS alerts.
  static const alert = 28.0;

  /// iOS sheets, near the phone's own corners.
  static const sheet = 34.0;

  /// Fully round ends.
  static const pill = 999.0;
}

/// The iOS style's controls that float over the page on frosted glass (`nav.frosted`).
abstract final class Glass {
  static const blur = 20.0;

  /// How much of the surface colour covers what's behind when frosted.
  static const tint = .7;

  /// Round buttons, and the height of capsules: buttons, groups, segmented controls.
  static const control = 44.0;

  /// Between a segmented control's track and its thumb.
  static const inset = 3.0;

  /// A page's own floating toolbar (a series' Read and its buttons).
  static const toolbar = 50.0;

  /// The page bar the buttons float in, leaving room around them.
  static const bar = 52.0;

  /// From the screen's edge to a floating button.
  static const margin = 12.0;

  /// An app bar's room for a glass back button.
  static const leadingWidth = control + 2 * margin;

  /// The fade under the page bar that content scrolls into.
  static const edgeFade = 20.0;
}

/// How long things move. Every animation goes through [of], so turning animations off
/// (Settings › Appearance) stops all of them.
/// Space between things.
abstract final class Gaps {
  /// The least between filled controls side by side or stacked (fields, pills, buttons) that
  /// don't touch as one group.
  static const min = 8.0;

  /// Between different tools in one toolbar (a segmented choice, a search box, a menu).
  static const wide = 12.0;

  /// Between the tiles of one settings group.
  static const tile = 2.0;
}

abstract final class Motion {
  /// Small things: a press, a chip, a badge.
  static const fast = Duration(milliseconds: 150);

  /// Bars, menus, popovers, a search field growing.
  static const medium = Duration(milliseconds: 200);

  /// Scrolling somewhere, whole pages.
  static const slow = Duration(milliseconds: 300);

  /// The system asks for less motion.
  static final reduced = ValueNotifier(false);

  static bool get on => switch (app.settings.s('theme.motion')) { 'on' => true, 'off' => false, _ => !reduced.value };

  /// For a Watch on what [on] reads.
  static List<Listenable> get parts => [app.settings.part('theme.motion'), reduced];

  /// [d], or nothing when animations are off.
  static Duration of(Duration d) => on ? d : Duration.zero;

  /// For sheets, dialogs and menus: the platform's own motion, or none.
  static AnimationStyle? get popup => on ? null : AnimationStyle.noAnimation;

  static Future<void> scroll(ScrollController c, double to, {Duration d = slow}) async {
    if (!c.hasClients) return;
    on ? await c.animateTo(to, duration: d, curve: Curves.easeOut) : c.jumpTo(to);
  }

  static Future<void> sheet(DraggableScrollableController c, double to, {Duration d = medium}) async {
    if (!c.isAttached) return;
    on ? await c.animateTo(to, duration: d, curve: Curves.easeOut) : c.jumpTo(to);
  }

  static Future<void> page(PageController c, int to, {Duration d = medium}) async {
    if (!c.hasClients) return;
    on ? await c.animateToPage(to, duration: d, curve: Curves.easeOut) : c.jumpToPage(to);
  }
}

/// Settings › Appearance › App size, as UiScale (main.dart) draws it. Only for sizes read
/// from the screen itself rather than MediaQuery, which already has it.
double get uiScale => app.settings.d('theme.uiScale').clamp(.5, 2.0);

/// Waits that aren't animations: typing pauses and hovers.
abstract final class Delays {
  static const typing = Duration(milliseconds: 450);
  static const autoSearch = Duration(milliseconds: 700);
  static const tooltip = Duration(milliseconds: 450);

  /// A new chapter's name in the reader, coming in and going included.
  static const chapterName = Duration(milliseconds: 2800);
  static const coverTooltip = Duration(milliseconds: 600);

  /// A chapter list's handle on touch, once the list stops.
  static const handle = Duration(seconds: 2);

  /// Before rows that went by fast can be used.
  static const rows = Duration(milliseconds: 80);
}

/// Fixed sizes: text that sits on pictures or follows a platform's own spec.
abstract final class TextSizes {
  /// Badges on covers, which keep their size so they don't hide the cover.
  static const badge = 11.5;

  /// Code in release notes.
  static const code = 13.0;

  /// The title under the Library's big covers on phones.
  static const bigCoverTitle = 20.0;

  /// iOS large titles.
  static const largeTitle = 34.0;
}

/// Text of the rows everything is made of (settings, lists, sheets), the same size
/// everywhere: the platform's body size.
abstract final class RowText {
  static TextStyle? title(BuildContext c) => Theme.of(c).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500);
  static TextStyle? help(BuildContext c) => Theme.of(c).textTheme.bodySmall?.copyWith(color: Theme.of(c).colorScheme.onSurfaceVariant);
}

/// Pass, warning and failure, readable on both themes.
abstract final class StatusColors {
  static Color ok(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? const Color(0xFF6CCB7E) : const Color(0xFF1E7B34);
  static Color warn(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? const Color(0xFFF0B254) : const Color(0xFF8A5A00);
  static Color bad(BuildContext c) => Theme.of(c).colorScheme.error;

  /// iOS system red in its Increase Contrast shade, for the filled button of an alert that
  /// destroys something: white on the standard reds (#FF3B30, #FF453A) is under 4.5:1.
  static Color iosRed(BuildContext c) => const Color(0xFFD70015);
}
