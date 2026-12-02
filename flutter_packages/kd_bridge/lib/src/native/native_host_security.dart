import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';

/// Cached host settings backed by the authoritative native hosting process.
class NativeHostSecurity implements HostSecurityAccess {
  NativeHostSecurity({required this.call});
  final Future<String> Function(String payload) call;
  HostSecuritySettings _settings = const HostSecuritySettings();
  SettingsLockState _lock = const SettingsLockState(hasPin: false, locked: false);
  int _pinRevision = 0;
  int _lockEventsSent = 0;
  final _changes = StreamController<HostSecuritySettings>.broadcast();
  final _locks = StreamController<SettingsLockState>.broadcast();
  Timer? _expiry;
  Future<void>? _locking;

  @override
  HostSecuritySettings get hostSecurity => _settings;
  @override
  Stream<HostSecuritySettings> get hostSecurityChanges => _changes.stream;
  @override
  bool get hasSettingsPin => _lock.hasPin;
  @override
  bool get settingsLocked => _lock.locked;
  @override
  DateTime? get settingsUnlockedUntil => _lock.unlockedUntil;
  @override
  Stream<SettingsLockState> get settingsLockStateChanges => _locks.stream;
  @override
  Stream<bool> get settingsLockChanges => settingsLockStateChanges.map((state) => state.locked);

  void receive(String payload) {
    final data = jsonDecode(payload);
    if (data is! Map<String, dynamic> || !data.containsKey('hostSecurity')) return;
    final settings = HostSecuritySettings.fromJson(data['hostSecurity'] as Map<String, dynamic>);
    if (_settings != settings) {
      _settings = settings;
      _changes.add(settings);
    }
    final hasPin = data['hasSettingsPin'] as bool;
    var locked = data['settingsLocked'] as bool;
    final deadline = data['settingsUnlockedUntilMs'] as int?;
    var until = !hasPin || locked || deadline == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(deadline, isUtc: true);
    final remaining = until?.difference(DateTime.now());
    if (remaining != null && remaining <= Duration.zero) {
      locked = true;
      until = null;
    }
    if (locked || !hasPin || until != _lock.unlockedUntil) {
      _expiry?.cancel();
      if (until != null) _expiry = Timer(remaining!, _expire);
    }
    final pinRevision = data['settingsPinRevision'] as int? ?? 0;
    final pinWritten = pinRevision > _pinRevision;
    _pinRevision = pinRevision;
    _updateLock(
      SettingsLockState(hasPin: hasPin, locked: locked, unlockedUntil: until),
      notify: pinWritten,
    );
  }

  void _updateLock(SettingsLockState next, {bool notify = false}) {
    final changed =
        next.hasPin != _lock.hasPin ||
        next.locked != _lock.locked ||
        next.unlockedUntil != _lock.unlockedUntil;
    _lock = next;
    if (changed || notify) {
      _lockEventsSent++;
      _locks.add(next);
    }
  }

  void _expire() {
    _updateLock(SettingsLockState(hasPin: hasSettingsPin, locked: hasSettingsPin));
  }

  Future<String> _request(Map<String, Object?> payload) async {
    await _locking;
    final result = await call(jsonEncode(payload));
    receive(result);
    return result;
  }

  Future<void> refresh() async {
    try {
      await _request({'kind': 'settings_state'});
    } on KdError catch (error) {
      if (error.code != 'unsupported') rethrow;
    }
  }

  /// Rechecks the native deadline before changing a protected application field.
  Future<void> checkUnlocked() async {
    try {
      await _request({'kind': 'settings_check'});
    } on KdError catch (error) {
      if (error.code != 'unsupported') rethrow;
    }
  }

  @override
  Future<void> setHostSecurity(HostSecuritySettings settings) async {
    if (settingsLocked) throw const KdError(KdErrorCode.settingsLocked);
    if (settings.idleDisconnectMinutes < 0 || settings.idleDisconnectMinutes > 1440) {
      throw const KdError(
        KdErrorCode.invalidArgument,
        'idleDisconnectMinutes must be 0 through 1440',
      );
    }
    await _request({'kind': 'host_security', 'host_security': settings.toJson()});
  }

  @override
  Future<void> setDeviceId(String id) async {
    await changeDeviceId(id);
  }

  /// Returns the authoritative identifier for immediate local identity updates.
  Future<String?> changeDeviceId(String id) async {
    final result = jsonDecode(await _request({'kind': 'device_id', 'id': id}));
    return result is String ? result : (result as Map<String, dynamic>)['deviceId'] as String?;
  }

  @override
  Future<void> unlockSettings(String pin) async {
    await _request({'kind': 'settings_unlock', 'text': pin});
    // Older services report only the locked flag.
    if (hasSettingsPin && !settingsLocked && settingsUnlockedUntil == null) {
      _expiry?.cancel();
      _expiry = Timer(const Duration(minutes: 5), _expire);
    }
  }

  @override
  void lockSettings() {
    _expiry?.cancel();
    _expire();
    // The API is synchronous; queue the native lock before any later mutation.
    final previous = _locking;
    _locking = () async {
      await previous;
      receive(await call(jsonEncode({'kind': 'settings_lock'})));
    }();
    // Retain a failure for the next mutation, while avoiding an unhandled future.
    unawaited(_locking!.catchError((Object _) {}));
  }

  @override
  Future<void> setSettingsPin(String? pin) async {
    final before = _lockEventsSent;
    await _request({'kind': 'settings_pin', 'password': pin});
    // A successful write can leave the same state on a service without a revision.
    if (before == _lockEventsSent) _updateLock(_lock, notify: true);
  }

  Future<void> dispose() async {
    _expiry?.cancel();
    await _locking;
    await Future.wait([_changes.close(), _locks.close()]);
  }
}
