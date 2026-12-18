import 'dart:async';

import '../api/errors.dart';
import '../api/virtual_display_driver.dart';
import '../cast_state.dart';

/// Driver installation scenarios for the Windows desktop settings mock.
class MockVirtualDisplayDriver implements VirtualDisplayDriverApi {
  MockVirtualDisplayDriver(this._delay, this._driverChanged);

  final Duration _delay;
  final void Function(String? reason) _driverChanged;
  final _changes = StreamController<VirtualDisplayDriverState>.broadcast();
  VirtualDisplayDriverState _state = VirtualDisplayDriverState.unavailable;
  KdError? _nextFailure;

  @override
  VirtualDisplayDriverState get state => _state;

  @override
  Stream<VirtualDisplayDriverState> get stateChanges =>
      castSnapshots(() => _state, _changes.stream);

  /// Selects a state to display, including unavailable and busy.
  void simulateState(VirtualDisplayDriverState state) {
    _publish(state);
    switch (state) {
      case VirtualDisplayDriverState.notInstalled:
        _driverChanged('noDriver');
      case VirtualDisplayDriverState.installed:
        _driverChanged(null);
      case VirtualDisplayDriverState.unavailable:
      case VirtualDisplayDriverState.busy:
        break;
    }
  }

  /// Makes the next eligible operation throw the supplied error.
  void simulateFailure(String code) {
    _nextFailure = KdError(code, 'Virtual display setup. Log: virtual-display-install.log');
  }

  void _publish(VirtualDisplayDriverState state) {
    if (_changes.isClosed || _state == state) return;
    _state = state;
    _changes.add(state);
  }

  Future<void> _run(VirtualDisplayDriverState success) async {
    final previous = _state;
    if (previous == VirtualDisplayDriverState.unavailable) {
      throw const KdError(KdErrorCode.virtualDisplayUnavailable);
    }
    if (previous == VirtualDisplayDriverState.busy) {
      throw const KdError('busy');
    }
    _publish(VirtualDisplayDriverState.busy);
    final failure = _nextFailure;
    _nextFailure = null;
    if (_delay != Duration.zero) {
      await Future<void>.delayed(_delay);
    } else {
      await Future<void>.value();
    }
    if (failure != null) {
      _publish(previous);
      throw failure;
    }
    if (!_changes.isClosed) simulateState(success);
  }

  @override
  Future<void> install() => _run(VirtualDisplayDriverState.installed);

  @override
  Future<void> remove() => _run(VirtualDisplayDriverState.notInstalled);

  Future<void> dispose() => _changes.close();
}
