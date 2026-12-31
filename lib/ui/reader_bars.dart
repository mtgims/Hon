part of 'reader_screen.dart';

/// The bars over the page: the chapter's title, its pages and the reader's tools.
mixin _ReaderBars on _ReaderBase {
  /// Page under the slider's thumb.
  double? seek;

  String get displayName => displayTitle(chapter.gallery);

  /// [title], marked while nothing read is kept.
  Widget _named(Widget title) => !app.settings.private
      ? title
      : Row(mainAxisSize: MainAxisSize.min, children: [
          Tooltip(message: tr('Private reading'), child: const Icon(Icons.visibility_off_outlined, size: 18)),
          const SizedBox(width: Gaps.min),
          Flexible(child: title),
        ]);

  int get _shownPage => (seek ?? page.toDouble()).round();

  // Apple's slider only in iOS style: an iPhone set to Android style keeps Material's.
  Widget _slider({bool apple = false}) => Directionality(
        textDirection: mode == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
        child: (apple ? Slider.adaptive : Slider.new)(
          value: _shownPage.toDouble(),
          max: count > 1 ? (count - 1).toDouble() : 1,
          divisions: count > 1 ? count - 1 : 1,
          label: '${_shownPage + 1}',
          onChanged: count < 2 ? null : (v) => setState(() => seek = v),
          // Pages load when the thumb is released, not while dragging.
          onChangeEnd: (v) {
            setState(() => seek = null);
            jumpTo(v.round());
          },
        ),
      );

  /// After a jump, back to the page it left.
  List<Widget> _jumpBack(BuildContext context) => [
        if (reading.jumpedFrom case (:final page, within: _))
          MergeSemantics(
            child: Tooltip(
              message: tr('Back to page {page}', {'page': page + 1}),
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface, padding: const EdgeInsets.symmetric(horizontal: 10)),
                icon: const Icon(Icons.undo, size: 20),
                label: ExcludeSemantics(child: Text('${page + 1}')),
                onPressed: jumpBack,
              ),
            ),
          ),
      ];

  /// At the page's side where there's room, else in a panel over it.
  Widget _chaptersButton(BuildContext context) => ReaderChapters.fits(context)
      ? IconButton(tooltip: tr('Chapters'), isSelected: _listKept || _listOver, icon: const Icon(Icons.list), onPressed: _toggleList)
      : IconButton(tooltip: tr('Chapters'), icon: const Icon(Icons.list), onPressed: () => unawaited(_pickChapter()));

  List<Widget> touchBars(BuildContext context) {
    final s = app.settings, p = Palette(context), text = Theme.of(context).textTheme;
    final bg = p.s.surface.withValues(alpha: .95);
    final shown = _shownPage;
    // f gets the button's context so its menu opens next to it.
    Widget tool(IconData i, String label, void Function(BuildContext) f, {bool on = false}) => Expanded(
          child: Builder(builder: (c) => InkWell(
            onTap: () => f(c),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(i, size: 23, color: on ? p.s.primary : p.s.onSurface),
                const SizedBox(height: 4),
                // Apart from the next tool's label when both fill their width.
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: SlotLabel(label, style: text.labelSmall?.copyWith(color: on ? p.s.primary : p.muted)),
                ),
              ]),
            ),
          )),
        );
    void choose(BuildContext at, String key, String now, void Function(String) set) => showActions(at, [
          MenuAct.header(opt(key).label),
          for (final e in opt(key).choiceLabels.entries) MenuAct(e.value, () => set(e.key), checked: now == e.key),
        ]);

    final tools = <(IconData, String, String, void Function(BuildContext), bool)>[
      (Icons.auto_stories_outlined, tr('Reading mode'), modeShortNames[mode]!, (c) => choose(c, 'reader.mode', mode, _setMode), false),
      // A strip has neither.
      if (!webtoon) ...[
        (
          Icons.fit_screen_outlined,
          tr('Page fit'),
          opt('reader.fit').choiceLabels[fit]!,
          (c) => choose(c, 'reader.fit', fit, (v) => s.pickFit(widget.gallery, v)),
          false
        ),
        (
          Icons.menu_book_outlined,
          tr('Pages'),
          _two(MediaQuery.sizeOf(context)) ? tr('Two pages') : tr('One page'),
          (c) => showActions(c, [MenuAct.header(tr('Pages')), ..._pagesActs]),
          false
        ),
      ],
      (Icons.tonality, tr('Page look'), tr('Look'), (_) => _lookSheet(), false),
      (
        switch (s.s('reader.orientation')) {
          'portrait' => Icons.stay_current_portrait,
          'landscape' => Icons.stay_current_landscape,
          _ => Icons.screen_rotation_outlined,
        },
        tr('Rotation'),
        tr('Rotation'),
        (c) => choose(c, 'reader.orientation', s.s('reader.orientation'), (v) => s.set('reader.orientation', v)),
        s.s('reader.orientation') != 'auto'
      ),
      (
        auto ? Icons.pause : Icons.play_arrow,
        auto ? tr('Stop auto-advance') : tr('Start auto-advance'),
        auto ? tr('Stop') : tr('Auto'),
        (_) => _toggleAuto(),
        auto
      ),
    ];
    if (iosStyle(context)) {
      // As Apple's readers: islands of glass floating over the page (one blur pass for all of
      // them), the title between the back and settings circles, the tools in a capsule with
      // auto-advance in a circle beside it, as the tab bar and its search. Tools are icons, named
      // on a long press and for VoiceOver.
      final pad = MediaQuery.paddingOf(context);
      Widget island(Widget child, {EdgeInsets? padding}) => glass(context, const StadiumBorder(),
          height: Glass.toolbar, padding: padding, shadow: .12, child: Material(type: MaterialType.transparency, child: child));
      Widget toolButton((IconData, String, String, void Function(BuildContext), bool) t) {
        final (icon, name, value, f, on) = t;
        return Builder(
          builder: (c) => Semantics(
            value: value == name ? null : value,
            child: IconButton(tooltip: name, icon: Icon(icon, color: on ? p.s.primary : null), onPressed: () => f(c)),
          ),
        );
      }

      final (rest, autoTool) = (tools.sublist(0, tools.length - 1), tools.last);
      return [
        Positioned.fill(
          child: BackdropGroup(
            child: Stack(children: [
              Positioned(
                top: pad.top + 6,
                left: pad.left + Glass.margin,
                right: pad.right + Glass.margin,
                child: Row(children: [
                  const GlassGroup([BackButton()]),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: glass(
                          context,
                          const StadiumBorder(),
                          height: Glass.control,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          shadow: .12,
                          child: Center(
                            widthFactor: 1,
                            child: _named(Text(displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
                          ),
                        ),
                      ),
                    ),
                  ),
                  GlassGroup([if (_ofSeries) _chaptersButton(context), IconButton(tooltip: tr('Reader settings'), icon: const Icon(Icons.tune), onPressed: _sheet)]),
                ]),
              ),
              Positioned(
                bottom: math.max(pad.bottom, Glass.margin),
                left: pad.left + Glass.margin,
                right: pad.right + Glass.margin,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      island(
                        Row(children: [
                          if (_ofSeries) _chapterButton(-_right),
                          ..._jumpBack(context),
                          Expanded(child: _slider(apple: true)),
                          // Not muted: under the glass a light page leaves grey too faint.
                          Text(tr('Page {at} of {n}', {'at': shown + 1, 'n': count}), style: text.labelMedium),
                          if (_ofSeries) _chapterButton(_right),
                        ]),
                        padding: _ofSeries ? const EdgeInsets.symmetric(horizontal: 4) : const EdgeInsets.fromLTRB(8, 0, 18, 0),
                      ),
                      const SizedBox(height: 8),
                      Row(children: [
                        Expanded(
                          child: island(Row(children: [for (final t in rest) Expanded(child: toolButton(t))]), padding: const EdgeInsets.symmetric(horizontal: 4)),
                        ),
                        const SizedBox(width: 10),
                        GlassGroup([toolButton(autoTool)], size: Glass.toolbar),
                      ]),
                    ]),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ];
    }

    return [
      Positioned(
        top: 0, left: 0, right: 0,
        child: Material(
          color: bg,
          child: SafeArea(
            bottom: false,
            child: SizedBox(
              height: 56,
              child: Row(children: [
                const BackButton(),
                Expanded(
                    child: _named(Text(displayName, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.25)))),
                if (_ofSeries) _chaptersButton(context),
                IconButton(tooltip: tr('Reader settings'), icon: const Icon(Icons.tune), onPressed: _sheet),
                const SizedBox(width: 4),
              ]),
            ),
          ),
        ),
      ),
      Positioned(
        bottom: 0, left: 0, right: 0,
        child: Material(
          color: bg,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Directionality(
                textDirection: mode == 'rtl' ? TextDirection.rtl : TextDirection.ltr,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(_ofSeries ? 4 : 16, 4, _ofSeries ? 4 : 16, 0),
                  child: Row(children: [
                    if (_ofSeries) _chapterButton(-1),
                    ..._jumpBack(context),
                    SizedBox(width: 34, child: Text('${shown + 1}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700))),
                    Expanded(child: _slider()),
                    SizedBox(width: 34, child: Text('$count', textAlign: TextAlign.center, style: TextStyle(color: p.muted))),
                    if (_ofSeries) _chapterButton(1),
                  ]),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Row(children: [
                  for (final (icon, _, value, f, on) in tools) tool(icon, value, f, on: on),
                ]),
              ),
            ]),
          ),
        ),
      ),
    ];
  }

  List<MenuAct> get _pagesActs {
    final set = app.settings.pagesFor(widget.gallery);
    final now = set != 'tablet' ? set : isTablet(context) ? 'landscape' : 'never';
    return [
      for (final (value, name) in [('never', tr('One page')), ('always', tr('Two pages')), ('landscape', tr('Two pages in landscape'))])
        MenuAct(name, () => app.settings.pickPages(widget.gallery, value), checked: value == now),
      const MenuAct.divider(),
      MenuAct(tr('Shift pages by one'), paired ? _shiftPages : null),
    ];
  }

  List<Widget> desktopBars(BuildContext context) {
    // Beside the chapters there may be room only for the icons.
    final named = viewW >= 760;
    return [
    Positioned.fill(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Material(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
        child: SafeArea(
          bottom: false,
          child: Row(children: [
            if (_listKept) const SizedBox(width: 16) else _barStart(context),
            Expanded(child: _named(Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)))),
            MenuButton(Icons.auto_stories_outlined, tr('Reading mode'), label: !named ? null : modeNames[mode], () => [
                  for (final e in modeNames.entries) MenuAct(e.value, () => _setMode(e.key), checked: mode == e.key),
                ]),
            if (!webtoon) ...[
              MenuButton(Icons.fit_screen_outlined, tr('Page fit'), label: !named ? null : tr('Fit'), () => [
                    for (final e in opt('reader.fit').choiceLabels.entries)
                      MenuAct(e.value, () => app.settings.pickFit(widget.gallery, e.key), checked: fit == e.key),
                  ]),
              MenuButton(Icons.chrome_reader_mode_outlined, tr('Pages'),
                  label: !named ? null : _two(MediaQuery.sizeOf(context)) ? tr('Two pages') : tr('One page'), () => _pagesActs),
            ],
            if (app.settings.b('reader.zoomButtons')) ...[
              IconButton(tooltip: tr('Zoom out'), icon: const Icon(Icons.zoom_out), onPressed: () => act('zoomOut')),
              IconButton(tooltip: tr('Zoom in'), icon: const Icon(Icons.zoom_in), onPressed: () => act('zoomIn')),
            ],
            IconButton(
                tooltip: auto ? tr('Stop auto-advance') : tr('Start auto-advance'),
                icon: Icon(auto ? Icons.pause : Icons.play_arrow),
                onPressed: _toggleAuto),
            IconButton(tooltip: tr('Page look'), isSelected: lookOpen, icon: const Icon(Icons.tonality), onPressed: () => _showLook(!lookOpen)),
            IconButton(
                tooltip: tr('Reader settings'), isSelected: settingsOpen, icon: const Icon(Icons.tune), onPressed: () => _showSettings(!settingsOpen)),
            if (isDesktop(context))
              IconButton(tooltip: tr('Full screen (F)'), icon: const Icon(Icons.fullscreen), onPressed: _fullscreen),
            const SizedBox(width: 8),
          ]),
        ),
      ),
      // Between the bars, over the page: it stays as it is.
      Expanded(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_listOver)
            _panel(ReaderChapters(chapter.gallery, onRead: _readChapter, onKeep: _keepList, onShown: _closePanels)),
          const Spacer(),
          if (settingsOpen || lookOpen) _panel(_settingsPanel()),
        ]),
      ),
      Material(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: .94),
        child: SafeArea(
          top: false,
          child: Row(children: [
            const SizedBox(width: 8),
            if (_ofSeries) _chapterButton(-_right),
            _turnButton(-_right),
            // As wide as its last page's number, so the buttons after it stay put.
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: measureText(context, '$count / $count', _number, maxLines: 1).width),
              child: Text('${_shownPage + 1} / $count', textAlign: TextAlign.center, style: _number),
            ),
            _turnButton(_right),
            if (_ofSeries) _chapterButton(_right),
            ..._jumpBack(context),
            Expanded(child: _slider()),
          ]),
        ),
      ),
    ])),
      ];
  }

  static const _number = TextStyle(fontWeight: FontWeight.w600);

  /// Which way the buttons at the right go.
  int get _right => mode == 'rtl' ? -1 : 1;

  Widget _chapterButton(int d) => IconButton(
      tooltip: d > 0 ? tr('Next chapter') : tr('Previous chapter'),
      icon: Icon(d == _right ? Icons.skip_next : Icons.skip_previous),
      onPressed: () => unawaited(_skipChapter(d)));

  Widget _turnButton(int d) {
    final jump = defaultTargetPlatform == TargetPlatform.macOS ? 'Cmd' : chordLabel('Ctrl');
    final more = [
      tr('{key}: {n} pages', {'key': tr('Shift'), 'n': app.settings.i('reader.skip')}),
      if (_ofSeries) tr('{key}: chapter', {'key': jump}),
    ];
    return HeldButton(
      tooltip: '${d > 0 ? tr('Next page') : tr('Previous page')}\n${more.join(' · ')}',
      icon: Icon(d == _right ? Icons.chevron_right : Icons.chevron_left),
      onPressed: () {
        final keys = HardwareKeyboard.instance;
        if (_ofSeries && (keys.isControlPressed || keys.isMetaPressed)) return unawaited(_skipChapter(d));
        keys.isShiftPressed ? skip(d) : step(d);
      },
      onHeld: () => step(d, held: true),
    );
  }

  /// The way back and the chapter list: in the same place with the list open, kept open or closed.
  Widget _barStart(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [const BackButton(), if (_ofSeries) _chaptersButton(context)]);

  /// What the wheel does over it is its own.
  Widget _panel(Widget child) => Listener(onPointerSignal: (_) => wheelTaken = true, child: child);

  /// What the title being read has of its own, then what all share; without those that do nothing
  /// in its reading mode.
  List<Widget> _settings() {
    final s = app.settings, g = widget.gallery;
    Widget own(String key, String now, ValueChanged<String> pick) => OptTile(opt(key), key: ValueKey('own $key'), own: (now, pick));
    return [
      Section(title: tr('This title'), children: [
        own('reader.mode', mode, _setMode),
        if (!webtoon) ...[
          own('reader.fit', fit, (v) => s.pickFit(g, v)),
          own('reader.double', s.pagesFor(g), (v) => s.pickPages(g, v)),
          if (paired)
            FieldRow(
              key: const ValueKey('own reader.coverAlone'),
              title: opt('reader.coverAlone').label,
              small: true,
              control: AppSwitch(value: s.coverAloneFor(g), onChanged: (v) => s.pickCoverAlone(g, v)),
            ),
        ],
        ...ownLook(g, trims: !webtoon),
      ]),
      OptList('Reader', title: tr('All titles'), except: webtoon ? _paged : _strip),
    ];
  }

  static const _paged = {'reader.trim', 'reader.double', 'reader.coverAlone', 'reader.joinStrips', 'reader.fit', 'reader.wholePage', 'reader.keepZoom', 'reader.wheel'};
  static const _strip = {'reader.gap', 'reader.maxWidth', 'reader.wideFull', 'reader.stripSteady', 'reader.autoSmooth'};

  /// Applied as they change, on computers.
  Widget _settingsPanel() => Focus(
        focusNode: settingsFocus,
        canRequestFocus: false,
        skipTraversal: true,
        child: SizedBox(
          width: SidePanel.width,
          child: SidePanel(
            title: lookOpen ? tr('Page look') : tr('Reader settings'),
            onClose: _closePanels,
            child: ListView(
              key: ValueKey(lookOpen),
              primary: false,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: lookOpen ? [PageLook(widget.gallery, trims: !webtoon)] : _settings(),
            ),
          ),
        ),
      );

  void _lookSheet() => unawaited(showClearSheet(context, (_) => accented((_) => PageLook(widget.gallery, trims: !webtoon))));

  /// Applied as they change, on phones and tablets.
  void _sheet() => showListPanel<void>(
        context,
        builder: (c, scroll) => Padding(
          padding: EdgeInsets.only(top: isTablet(c) ? 16 : 0),
          child: ListenableBuilder(
            listenable: app.settings,
            builder: (c, _) => accented((_) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: _settings())),
          ),
        ),
      );

}

/// A button that repeats while it's held down, as a key does.
class HeldButton extends StatefulWidget {
  const HeldButton({super.key, required this.tooltip, required this.icon, required this.onPressed, required this.onHeld});
  final String tooltip;
  final Widget icon;

  /// [onHeld]: over and over, until it's let go.
  final VoidCallback onPressed, onHeld;

  @override
  State<HeldButton> createState() => _HeldButtonState();
}

class _HeldButtonState extends State<HeldButton> {
  Timer? _again;
  bool _repeated = false; // so letting go is no press of its own

  void _down(PointerDownEvent e) {
    _stop();
    _repeated = false;
    if (e.buttons != kPrimaryButton) return;
    _again = Timer(kLongPressTimeout, () {
      _repeated = true;
      _again = Timer.periodic(const Duration(milliseconds: 50), (_) => widget.onHeld());
    });
  }

  void _stop([PointerEvent? _]) => _again?.cancel();

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: _down,
        onPointerUp: _stop,
        onPointerCancel: _stop,
        child: IconButton(
          tooltip: widget.tooltip,
          icon: widget.icon,
          onPressed: () {
            if (!_repeated) widget.onPressed();
            _repeated = false;
          },
        ),
      );
}
