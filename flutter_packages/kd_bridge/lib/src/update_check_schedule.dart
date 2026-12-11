import 'dart:async';

/// Runs an immediate check and then checks every six hours until stopped.
class UpdateCheckSchedule {
  UpdateCheckSchedule(this._check);

  final Future<void> Function() _check;
  Timer? _timer;

  void start({Future<void> Function()? initialCheck}) {
    if (_timer != null) return;
    unawaited((initialCheck ?? _check)());
    _timer = Timer.periodic(const Duration(hours: 6), (_) => unawaited(_check()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
