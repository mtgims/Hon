import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import 'widgets.dart' show CoverSettled;

/// The cover of the title [of] is about. Another title's comes in over the one before, once it has
/// something to show.
class CoverLayers extends StatefulWidget {
  const CoverLayers({super.key, required this.of, required this.child});
  final String of;
  final Widget child;
  @override
  State<CoverLayers> createState() => _CoverLayersState();
}

class _Layer {
  _Layer(this.of, this.child, TickerProvider vsync) : shown = AnimationController(vsync: vsync);
  final key = GlobalKey();
  final String of;
  Widget child;
  final AnimationController shown;
}

class _CoverLayersState extends State<CoverLayers> with TickerProviderStateMixin {
  /// The last is the title's now; each hides those before it once it's all there.
  late final _layers = [_Layer(widget.of, widget.child, this)];

  @override
  void didUpdateWidget(CoverLayers old) {
    super.didUpdateWidget(old);
    if (_layers.last.of != widget.of) {
      _drop(_layers.where((l) => l.shown.value == 0).toList());
      if (_layers.lastOrNull?.of != widget.of) _layers.add(_Layer(widget.of, widget.child, this));
    }
    _layers.last.child = widget.child;
  }

  void _drop(List<_Layer> gone) {
    for (final l in gone) {
      _layers.remove(l);
      l.shown.dispose();
    }
  }

  void _show(_Layer l) {
    if (!_layers.contains(l) || l.shown.value > 0 || l.shown.isAnimating) return;
    l.shown.duration = Motion.of(Motion.slow);
    l.shown.forward().then((_) {
      if (mounted && _layers.contains(l)) setState(() => _drop(_layers.sublist(0, _layers.indexOf(l))));
    });
  }

  @override
  void dispose() {
    _drop([..._layers]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        for (final l in _layers)
          NotificationListener<CoverSettled>(
            key: l.key,
            onNotification: (_) {
              _show(l);
              return true;
            },
            child: FadeTransition(opacity: l.shown, child: l.child),
          ),
      ]);
}

/// [child], drawn once its cover has something to show and kept as a picture: scrolling moves that
/// one, where a phone would work out a blur again for every frame.
class KeptPicture extends StatefulWidget {
  const KeptPicture({super.key, required this.child});
  final Widget child;
  @override
  State<KeptPicture> createState() => _KeptPictureState();
}

class _KeptPictureState extends State<KeptPicture> {
  final _picture = SnapshotController();

  @override
  void didUpdateWidget(KeptPicture old) {
    super.didUpdateWidget(old);
    _picture.clear();
  }

  @override
  void dispose() {
    _picture.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<CoverSettled>(
        onNotification: (_) {
          _picture
            ..allowSnapshotting = true
            ..clear();
          return false;
        },
        child: SnapshotWidget(controller: _picture, child: widget.child),
      );
}
