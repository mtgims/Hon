import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../platform/battery.dart';
import 'tokens.dart';

/// The time and the battery over a page. Built again by itself, on the minute and when the battery
/// changes, so nothing around it is.
class ReaderClock extends StatefulWidget {
  const ReaderClock({super.key, required this.style});
  final TextStyle style;

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  @override
  State<ReaderClock> createState() => _ReaderClockState();
}

class _ReaderClockState extends State<ReaderClock> {
  Timer? _minute;
  Battery? _battery;
  late final StreamSubscription<Battery> _changes;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _wait();
    _changes = batteryChanges().listen((b) => setState(() => _battery = b), onError: (Object _) {});
    // Timers stand still while the device sleeps.
    _life = AppLifecycleListener(onShow: _tick);
  }

  void _wait() {
    final now = ReaderClock.now();
    _minute = Timer(Duration(seconds: 60 - now.second) - Duration(milliseconds: now.millisecond), _tick);
  }

  void _tick() {
    _minute?.cancel();
    setState(_wait);
  }

  @override
  void dispose() {
    _minute?.cancel();
    unawaited(_changes.cancel());
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = TimeOfDay.fromDateTime(ReaderClock.now()).format(context), b = _battery;
    return RepaintBoundary(
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(time, style: widget.style),
        if (b != null) ...[
          const SizedBox(width: Gaps.min),
          Icon(b.charging ? Icons.battery_charging_full : Icons.battery_full, size: 14, color: widget.style.color, shadows: widget.style.shadows),
          Text('${b.percent}%', semanticsLabel: tr('Battery {n}%', {'n': b.percent}), style: widget.style),
        ],
      ]),
    );
  }
}
