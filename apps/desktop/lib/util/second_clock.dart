import 'dart:async';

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
class SecondTicker extends StatelessWidget {
  const SecondTicker({super.key, required this.builder});

  final Widget Function(BuildContext context, DateTime now) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: SecondClock.instance,
    builder: (context, _) => builder(context, SecondClock.instance.now),
  );
}
