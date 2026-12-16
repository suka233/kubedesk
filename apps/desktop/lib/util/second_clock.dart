import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

/// One clock that ticks once a second, shared by everything that shows for
/// how long something has lasted. Because every number is computed from the
/// same tick, the home page, the banner and the control window always agree.
///
/// The timer only runs while somebody listens.
class SecondClock extends ChangeNotifier {
  SecondClock._();

  static final SecondClock instance = SecondClock._();

  /// Where the time comes from. Tests replace it to move time along; read it
  /// through [currentTime] so that everything uses the same time.
  static DateTime Function() source = DateTime.now;

  /// The time right now, from [source].
  static DateTime currentTime() => source();

  Timer? _timer;
  DateTime _now = source();

  /// The time of the latest tick (of the moment the first listener came,
  /// until the first tick).
  DateTime get now => _now;

  @override
  void addListener(VoidCallback listener) {
    if (!hasListeners) {
      _now = source();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        _now = source();
        notifyListeners();
      });
    }
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }
}

/// Rebuilds its child every second with the time of the shared [SecondClock].
///
/// It skips the ticks while its part of the tree has its tickers off (the
/// window is not on screen, the tab is not the shown one), so a window nobody
/// sees costs no frames, and the clock stops when no ticker is left.
class SecondTicker extends StatefulWidget {
  const SecondTicker({super.key, required this.builder});

  final Widget Function(BuildContext context, DateTime now) builder;

  @override
  State<SecondTicker> createState() => _SecondTickerState();
}

class _SecondTickerState extends State<SecondTicker> {
  ValueListenable<TickerModeData>? _shown;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.getValuesNotifier(context);
    if (!identical(shown, _shown)) {
      _shown?.removeListener(_onShownChanged);
      _shown = shown..addListener(_onShownChanged);
    }
    _follow();
  }

  /// Listens to the clock while the ticker is on screen.
  void _follow() {
    final follow = _shown!.value.enabled;
    if (follow == _listening) return;
    _listening = follow;
    if (follow) {
      SecondClock.instance.addListener(_tick);
    } else {
      SecondClock.instance.removeListener(_tick);
    }
  }

  /// A ticker that comes back on screen shows the time of now, not the one it
  /// went away with.
  void _onShownChanged() {
    final was = _listening;
    _follow();
    if (_listening && !was) setState(() {});
  }

  void _tick() => setState(() {});

  @override
  void dispose() {
    _shown?.removeListener(_onShownChanged);
    if (_listening) SecondClock.instance.removeListener(_tick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _listening ? SecondClock.instance.now : SecondClock.currentTime());
}
