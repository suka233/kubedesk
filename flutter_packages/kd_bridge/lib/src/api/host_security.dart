import 'package:flutter/foundation.dart';

import 'client.dart';
import 'models.dart';

/// The PIN gate state when a lock event was emitted.
@immutable
class SettingsLockState {
  const SettingsLockState({required this.hasPin, required this.locked, this.unlockedUntil});

  final bool hasPin;
  final bool locked;

  /// The host's temporary unlock deadline, if available.
  final DateTime? unlockedUntil;
}

/// Host settings and the process-local PIN gate for protected preferences.
abstract interface class HostSecurityAccess {
  HostSecuritySettings get hostSecurity;
  Stream<HostSecuritySettings> get hostSecurityChanges;

  /// Throws invalidArgument (with a field name), settingsLocked or managed.
  Future<void> setHostSecurity(HostSecuritySettings settings);

  /// Throws idTaken, invalidArgument, settingsLocked, managed or offline.
  Future<void> setDeviceId(String id);

  bool get hasSettingsPin;
  bool get settingsLocked;

  /// The temporary unlock deadline, or null when locked, unprotected, or unavailable.
  DateTime? get settingsUnlockedUntil;

  /// Lock state notifications, including each successful PIN write.
  Stream<SettingsLockState> get settingsLockStateChanges;

  /// The locked flag from each notification on [settingsLockStateChanges].
  Stream<bool> get settingsLockChanges;

  /// Throws wrongPassword, or rateLimited after five consecutive failures.
  Future<void> unlockSettings(String pin);
  void lockSettings();

  /// Null clears the PIN; an existing PIN requires prior unlock.
  Future<void> setSettingsPin(String? pin);
}

/// The server and security preference fields protected by a settings PIN.
bool protectedSettingsChanged(AppSettings old, AppSettings next) =>
    old.proxy != next.proxy ||
    old.serverAddress != next.serverAddress ||
    old.approvalMode != next.approvalMode ||
    old.otpLength != next.otpLength ||
    old.launchAtLogin != next.launchAtLogin ||
    old.defaultPermissions.length != next.defaultPermissions.length ||
    !old.defaultPermissions.containsAll(next.defaultPermissions);

extension KubeDeskHostSecurity on KubeDeskClient {
  /// Null when this client has no host-security controls (for example a viewer-only build).
  HostSecurityAccess? get hostSecurityAccess {
    final client = this;
    return client is HostSecurityAccess ? client as HostSecurityAccess : null;
  }
}
