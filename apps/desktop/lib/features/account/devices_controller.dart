import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// The signed-in account's devices: the last list, whether a load runs, the
/// error of a load that had nothing to show, and whether the list on screen is
/// older than the last attempt.
class DevicesController extends ChangeNotifier {
  DevicesController(this._account, {required this.onNotSignedIn});

  final AccountService _account;

  /// The server says there is no signed-in user (any more).
  final VoidCallback onNotSignedIn;

  List<AccountDevice>? _devices;
  bool _loading = false;
  bool _loadAgain = false;
  KdError? _error;
  bool _stale = false;
  bool _disposed = false;

  /// The local device first, then online devices, then by alias or name; null
  /// before the first load.
  List<AccountDevice>? get devices => _devices;
  bool get loading => _loading;

  /// Why the first load failed; null once there is a list to show.
  KdError? get error => _error;

  /// The last load failed while there is an older list to show.
  bool get stale => _stale;

  /// Loads the list. A [quiet] load (the periodic refresh, a change of the
  /// server state) shows no progress. A load that fails keeps the list that is
  /// there and marks it [stale]; without one it ends in [error]. A load asked
  /// for while another one runs starts again as soon as that one is done, so
  /// that it cannot miss a change that happened in between.
  Future<void> load({bool quiet = false}) async {
    if (_loading) {
      _loadAgain = true;
      return;
    }
    _loading = true;
    if (!quiet) _error = null;
    _notify();
    try {
      final list = await _account.devices();
      if (_disposed) return;
      _devices = sorted(list);
      _error = null;
      _stale = false;
    } on Object catch (e) {
      if (_disposed) return;
      final error = e is KdError ? e : KdError('unknown', '$e');
      if (error.code == KdErrorCode.notSignedIn) {
        _loading = false;
        _loadAgain = false;
        _notify();
        onNotSignedIn();
        return;
      }
      if (_devices == null) {
        _error = error;
      } else {
        _stale = true;
      }
    }
    _loading = false;
    _notify();
    if (_loadAgain) {
      _loadAgain = false;
      unawaited(load(quiet: true));
    }
  }

  /// Takes the device with [id] out of the account's list and reads the list
  /// again. Throws the [KdError] when the server refuses.
  Future<void> release(String id) async {
    try {
      await _account.releaseDevice(id);
    } on Object catch (e) {
      final error = e is KdError ? e : KdError('unknown', '$e');
      if (error.code == KdErrorCode.notSignedIn && !_disposed) onNotSignedIn();
      throw error;
    }
    if (_disposed) return;
    _devices = [
      for (final d in _devices ?? const <AccountDevice>[])
        if (d.id != id) d,
    ];
    _notify();
    unawaited(load(quiet: true));
  }

  /// The device with [id] (compared without regard to case), if known.
  AccountDevice? find(String id) {
    final lower = id.toLowerCase();
    for (final d in _devices ?? const <AccountDevice>[]) {
      if (d.id.toLowerCase() == lower) return d;
    }
    return null;
  }

  /// This computer first, then online devices, then by the name the user sees.
  static List<AccountDevice> sorted(List<AccountDevice> list) {
    String shown(AccountDevice d) => (d.alias?.trim().isNotEmpty ?? false) ? d.alias! : d.name;
    return [...list]..sort((a, b) {
      if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
      if (a.online != b.online) return a.online ? -1 : 1;
      return shown(a).toLowerCase().compareTo(shown(b).toLowerCase());
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
