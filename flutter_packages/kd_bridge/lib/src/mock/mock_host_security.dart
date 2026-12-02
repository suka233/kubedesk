import 'dart:async';

import '../api/client.dart';
import '../api/errors.dart';
import '../api/host_security.dart';
import '../api/models.dart';
import 'mock_options.dart';

/// In-memory host policy and PIN gate, with deterministic clock controls.
mixin MockHostSecurity on KubeDeskClient implements HostSecurityAccess {
  MockOptions get options;
  String get mockServerAddress;
  void updateMockDeviceId(String id);

  HostSecuritySettings _security = const HostSecuritySettings();
  final _securityChanges = StreamController<HostSecuritySettings>.broadcast();
  final _lockChanges = StreamController<SettingsLockState>.broadcast();
  String? _pin;
  DateTime? _unlockedUntil;
  DateTime? _blockedUntil;
  int _wrong = 0;
  Duration _clockOffset = Duration.zero;
  Timer? _unlockTimer;

  /// Identifiers reserved by another pretend device.
  final Set<String> mockTakenDeviceIds = {'taken'};

  DateTime get _now => DateTime.now().add(_clockOffset);
  @override
  HostSecuritySettings get hostSecurity => _security;
  @override
  Stream<HostSecuritySettings> get hostSecurityChanges => _securityChanges.stream;
  @override
  bool get hasSettingsPin => _pin != null;
  @override
  bool get settingsLocked => hasSettingsPin && settingsUnlockedUntil == null;
  @override
  DateTime? get settingsUnlockedUntil {
    final until = _unlockedUntil;
    return until != null && _now.isBefore(until) ? until : null;
  }

  @override
  Stream<SettingsLockState> get settingsLockStateChanges => _lockChanges.stream;
  @override
  Stream<bool> get settingsLockChanges => settingsLockStateChanges.map((state) => state.locked);

  void _emitLockState() => _lockChanges.add(
    SettingsLockState(
      hasPin: hasSettingsPin,
      locked: settingsLocked,
      unlockedUntil: settingsUnlockedUntil,
    ),
  );

  void _scheduleExpiry() {
    _unlockTimer?.cancel();
    final until = settingsUnlockedUntil;
    if (options.animate && until != null) {
      _unlockTimer = Timer(until.difference(_now), lockSettings);
    }
  }

  /// Fails before a protected mock operation changes any state.
  void requireMockSettingsUnlocked() {
    if (settingsLocked) throw const KdError(KdErrorCode.settingsLocked);
  }

  /// Supplies administrator-owned metadata for previews and tests.
  void simulateHostSecurity(HostSecuritySettings settings) {
    _security = settings;
    _securityChanges.add(settings);
  }

  /// Advances expiry and retry deadlines without waiting in a component test.
  void advanceSettingsClock(Duration elapsed) {
    final wasLocked = settingsLocked;
    _clockOffset += elapsed;
    _scheduleExpiry();
    if (settingsLocked != wasLocked) _emitLockState();
  }

  @override
  Future<void> setHostSecurity(HostSecuritySettings settings) async {
    requireMockSettingsUnlocked();
    if (settings.idleDisconnectMinutes < 0 || settings.idleDisconnectMinutes > 1440) {
      throw const KdError(
        KdErrorCode.invalidArgument,
        'idleDisconnectMinutes must be 0 through 1440',
      );
    }
    if (settings.ipAllowlist.length > 256 ||
        settings.ipAllowlist.any((entry) => !_validNetwork(entry))) {
      throw const KdError(
        KdErrorCode.invalidArgument,
        'ipAllowlist must contain IP addresses or CIDR networks',
      );
    }
    if (settings.recordingDirectory.contains('\u0000')) {
      throw const KdError(
        KdErrorCode.invalidArgument,
        'recordingDirectory contains a null character',
      );
    }
    final before = _security.toJson();
    final after = settings.toJson();
    for (final name in _security.managed) {
      final a = before[name];
      final b = after[name];
      if (a.toString() != b.toString()) throw KdError(KdErrorCode.managed, name);
    }
    simulateHostSecurity(
      settings.copyWith(
        managed: _security.managed,
        serverIdleDisconnectMinutes: _security.serverIdleDisconnectMinutes,
      ),
    );
  }

  bool _validNetwork(String value) {
    try {
      final parts = value.split('/');
      if (parts.length > 2) return false;
      final v6 = parts[0].contains(':');
      if (v6) {
        Uri.parseIPv6Address(parts[0]);
      } else {
        Uri.parseIPv4Address(parts[0]);
      }
      final prefix = parts.length == 1 ? (v6 ? 128 : 32) : int.parse(parts[1]);
      return prefix >= 0 && prefix <= (v6 ? 128 : 32);
    } on FormatException {
      return false;
    }
  }

  @override
  Future<void> setDeviceId(String id) async {
    requireMockSettingsUnlocked();
    if (_security.managed.contains('deviceId')) {
      throw const KdError(KdErrorCode.managed, 'deviceId');
    }
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_-]{1,31}$').hasMatch(id)) {
      throw const KdError(KdErrorCode.invalidArgument, 'deviceId is invalid');
    }
    if (mockServerAddress.isEmpty || !currentServerStatus.isOnline) {
      throw const KdError(KdErrorCode.offline);
    }
    final normalized = id.toLowerCase();
    if (mockTakenDeviceIds.any((taken) => taken.toLowerCase() == normalized)) {
      throw const KdError(KdErrorCode.idTaken);
    }
    updateMockDeviceId(normalized);
  }

  @override
  Future<void> unlockSettings(String pin) async {
    if (_blockedUntil != null && _now.isBefore(_blockedUntil!)) {
      throw const KdError(KdErrorCode.rateLimited);
    }
    if (_blockedUntil != null) {
      _wrong = 0;
      _blockedUntil = null;
    }
    if (!hasSettingsPin) return;
    if (_pin != pin) {
      _wrong++;
      if (_wrong >= 5) {
        _blockedUntil = _now.add(const Duration(seconds: 60));
        throw const KdError(KdErrorCode.rateLimited);
      }
      throw const KdError(KdErrorCode.wrongPassword);
    }
    _wrong = 0;
    _unlockedUntil = _now.add(const Duration(minutes: 5));
    _scheduleExpiry();
    _emitLockState();
  }

  @override
  void lockSettings() {
    _unlockTimer?.cancel();
    _unlockedUntil = null;
    _emitLockState();
  }

  @override
  Future<void> setSettingsPin(String? pin) async {
    requireMockSettingsUnlocked();
    if (pin != null && !RegExp(r'^[0-9]{4,12}$').hasMatch(pin)) {
      throw const KdError(KdErrorCode.invalidArgument, 'PIN must contain 4 through 12 digits');
    }
    _pin = pin;
    lockSettings();
  }

  void disposeHostSecurity() {
    _unlockTimer?.cancel();
    unawaited(_securityChanges.close());
    unawaited(_lockChanges.close());
  }
}
