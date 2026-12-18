import 'dart:async';
import 'dart:io';

import '../api/errors.dart';
import '../api/virtual_display_driver.dart';
import '../cast_state.dart';

class NativeVirtualDisplayDriver implements VirtualDisplayDriverApi {
  NativeVirtualDisplayDriver(this._call, this._refreshHostSupport);

  final Future<dynamic> Function(String action) _call;
  final Future<void> Function() _refreshHostSupport;
  final _changes = StreamController<VirtualDisplayDriverState>.broadcast();
  VirtualDisplayDriverState _state = VirtualDisplayDriverState.unavailable;
  bool _disposed = false;
  bool _refreshing = false;
  int _revision = 0;

  @override
  VirtualDisplayDriverState get state => _state;

  @override
  Stream<VirtualDisplayDriverState> get stateChanges =>
      castSnapshots(() => _state, _changes.stream);

  void _publish(VirtualDisplayDriverState state) {
    if (_disposed || _state == state) return;
    _state = state;
    _changes.add(state);
  }

  Future<VirtualDisplayDriverState> _inspect() async => switch (await _call('driver_state')) {
    'notInstalled' => VirtualDisplayDriverState.notInstalled,
    'installed' => VirtualDisplayDriverState.installed,
    'busy' => VirtualDisplayDriverState.busy,
    _ => VirtualDisplayDriverState.unavailable,
  };

  Future<void> refresh() async {
    if (!Platform.isWindows || _disposed || _refreshing) return;
    _refreshing = true;
    final revision = _revision;
    try {
      final state = await _inspect();
      if (revision == _revision && !_operating) _publish(state);
    } on KdError {
      // Retain the previous snapshot while the client starts or changes hosts.
    } finally {
      _refreshing = false;
    }
  }

  bool _operating = false;

  Future<void> _run(String action) async {
    if (_disposed || _state == VirtualDisplayDriverState.unavailable) {
      throw const KdError(KdErrorCode.virtualDisplayUnavailable);
    }
    if (_operating || _state == VirtualDisplayDriverState.busy) {
      throw const KdError('busy', 'A virtual display driver operation is in progress');
    }
    _operating = true;
    _revision++;
    var next = _state;
    _publish(VirtualDisplayDriverState.busy);
    try {
      await _call(action);
    } finally {
      try {
        if (!_disposed) {
          next = await _inspect();
          await _refreshHostSupport();
        }
      } on KdError {
        // The next poll can recover the snapshot after a runtime transition.
      } finally {
        _revision++;
        _operating = false;
        _publish(next);
      }
    }
  }

  @override
  Future<void> install() => _run('install_driver');

  @override
  Future<void> remove() => _run('remove_driver');

  Future<void> dispose() {
    _disposed = true;
    return _changes.close();
  }
}
