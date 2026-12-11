import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../util/second_clock.dart';

/// When the last update check finished without failing, as far as this run of
/// the app saw it. The updater does not report the time itself, so a check that
/// ended before the log was attached is not known, and neither is any check of an
/// earlier run.
class UpdateCheckLog extends ChangeNotifier {
  UpdateCheckLog._(DesktopMaintenance maintenance) : _phase = maintenance.currentUpdate.phase {
    // Listens for as long as the updater lives, so the subscription is never cancelled.
    maintenance.updates.listen(_onStatus);
  }

  static final _logs = Expando<UpdateCheckLog>('UpdateCheckLog');

  /// The log of [maintenance]. The first call starts it.
  static UpdateCheckLog of(DesktopMaintenance maintenance) =>
      _logs[maintenance] ??= UpdateCheckLog._(maintenance);

  UpdatePhase _phase;
  DateTime? _lastChecked;

  /// Local time of the last finished check; null while none was seen.
  DateTime? get lastChecked => _lastChecked;

  void _onStatus(UpdateStatus status) {
    final finished =
        _phase == UpdatePhase.checking &&
        status.phase != UpdatePhase.checking &&
        status.phase != UpdatePhase.failed &&
        status.phase != UpdatePhase.disabled;
    _phase = status.phase;
    if (!finished) return;
    _lastChecked = SecondClock.currentTime();
    notifyListeners();
  }
}
