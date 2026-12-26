import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'kit/kit.dart';
import 'tokens.dart';

/// The keys a desktop page answers wherever the focus is: Page Up, Page Down, Home and End scroll
/// its main list, and the menu key or Shift+F10 opens the focused item's menu, as a right click on
/// it does.
class PageKeys extends StatefulWidget {
  const PageKeys({super.key, required this.child});
  final Widget child;
  @override
  State<PageKeys> createState() => _PageKeysState();
}

class _PageKeysState extends State<PageKeys> {
  /// The list being scrolled and where to, so a key held down adds up.
  ScrollPosition? _list;
  double _to = 0;

  static final _scrolls = {LogicalKeyboardKey.pageUp, LogicalKeyboardKey.pageDown, LogicalKeyboardKey.home, LogicalKeyboardKey.end};

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || !isDesktop(context) || typingInField) return KeyEventResult.ignored;
    final h = HardwareKeyboard.instance, k = e.logicalKey;
    if (h.isControlPressed || h.isAltPressed || h.isMetaPressed) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.f10 && h.isShiftPressed) {
      return e is KeyDownEvent && _menu() ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (h.isShiftPressed || !_scrolls.contains(k)) {
      return KeyEventResult.ignored;
    }
    final at = _mainList();
    if (at == null) return KeyEventResult.ignored;
    final from = identical(at, _list) && at.isScrollingNotifier.value ? _to : at.pixels, page = at.viewportDimension * .85;
    _list = at;
    _to = switch (k) {
      LogicalKeyboardKey.home => at.minScrollExtent,
      LogicalKeyboardKey.end => at.maxScrollExtent,
      LogicalKeyboardKey.pageUp => from - page,
      _ => from + page,
    }
        .clamp(at.minScrollExtent, at.maxScrollExtent);
    at.moveTo(_to, duration: Motion.of(Motion.fast), curve: Curves.easeOut);
    return KeyEventResult.handled;
  }

  /// The largest list that scrolls up and down in the page or dialog on top.
  ScrollPosition? _mainList() {
    final focused = FocusManager.instance.primaryFocus?.context;
    final top = (focused == null ? null : ModalRoute.of(focused)?.subtreeContext) ?? context;
    ScrollPosition? found;
    var largest = 0.0;
    void look(Element el) {
      final w = el.widget;
      // Pages under another and sections not shown.
      if (w is Offstage && w.offstage || w is TickerMode && !w.enabled) return;
      if (el is StatefulElement && el.state is ScrollableState) {
        final at = (el.state as ScrollableState).position, box = el.findRenderObject();
        if (at.axis == Axis.vertical && at.hasContentDimensions && at.maxScrollExtent > at.minScrollExtent && box is RenderBox && box.hasSize) {
          final area = box.size.width * box.size.height;
          if (area > largest) {
            largest = area;
            found = at;
          }
        }
      }
      el.visitChildElements(look);
    }

    top.visitChildElements(look);
    return found;
  }

  bool _menu() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    var opened = false;
    bool open(Element el) {
      final tap = switch (el.widget) {
        InkResponse(:final onSecondaryTapUp) => onSecondaryTapUp,
        GestureDetector(:final onSecondaryTapUp) => onSecondaryTapUp,
        _ => null,
      };
      final box = el.findRenderObject();
      if (tap != null && box is RenderBox) {
        final at = box.size.center(Offset.zero);
        tap(TapUpDetails(kind: PointerDeviceKind.mouse, localPosition: at, globalPosition: box.localToGlobal(at)));
        opened = true;
      }
      return !opened && el.widget is! Navigator;
    }

    if (open(focused as Element)) focused.visitAncestorElements(open);
    return opened;
  }

  @override
  Widget build(BuildContext context) => Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _key, child: widget.child);
}

/// The sidebar's sections and what's under them are one stop of the Tab key, on the one shown;
/// the arrow keys go through them.
class SidebarFocus extends ReadingOrderTraversalPolicy {
  @override
  Iterable<FocusNode> sortDescendants(Iterable<FocusNode> descendants, FocusNode currentNode) {
    final all = super.sortDescendants(descendants, currentNode).toList();
    final items = all.where((n) => SidebarStop.of(n) != null).toList();
    final stop = items.contains(currentNode) ? currentNode : items.where((n) => SidebarStop.of(n)!).firstOrNull ?? items.firstOrNull;
    return [for (final n in all) if (SidebarStop.of(n) == null || n == stop) n];
  }
}

/// Marks an item of the sidebar for [SidebarFocus].
class SidebarStop extends InheritedWidget {
  const SidebarStop({super.key, required this.selected, required super.child});
  final bool selected;

  /// Whether the item [n] is in is the one shown; null outside the items.
  static bool? of(FocusNode n) => n.context?.getInheritedWidgetOfExactType<SidebarStop>()?.selected;

  @override
  bool updateShouldNotify(SidebarStop old) => false;
}
