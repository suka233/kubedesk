import 'dart:async';

import 'errors.dart';
import 'models.dart';
import 'session.dart';

enum KvmEdge { left, right, top, bottom }

enum KvmRole { idle, sending, receiving }

class KvmScreen {
  const KvmScreen({
    required this.deviceId,
    required this.displayId,
    required this.width,
    required this.height,
    required this.x,
    required this.y,
  });

  final String deviceId;
  final String displayId;
  final int width;
  final int height;
  final double x;
  final double y;
}

class KvmMember {
  const KvmMember({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.online,
    required this.direct,
    required this.swapCtrlCommand,
    required this.screens,
  });

  final String deviceId;
  final String name;
  final String platform;
  final bool online;
  final bool direct;
  final bool swapCtrlCommand;
  final List<KvmScreen> screens;
}

class KvmCandidate {
  const KvmCandidate({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.sameAccount,
  });

  final String deviceId;
  final String name;
  final String platform;
  final bool sameAccount;
}

enum KvmPermission {
  granted,
  needAccessibility,
  needInputMonitoring,
  needBoth,
  notApplicable,
}

class KvmState {
  const KvmState({
    required this.enabled,
    required this.role,
    this.peerId,
    required this.members,
    required this.captureSupported,
    required this.permission,
    required this.secureInputActive,
    required this.releaseHotkey,
    required this.requireModifier,
    this.translatedKeys = false,
  });

  final bool enabled;
  final KvmRole role;
  final String? peerId;
  final List<KvmMember> members;
  final bool captureSupported;
  final KvmPermission permission;
  final bool secureInputActive;
  final String releaseHotkey;
  final bool requireModifier;

  /// When enabled, printable characters use the source keyboard layout.
  final bool translatedKeys;
}

class KvmInvite {
  KvmInvite({
    required this.fromId,
    required this.fromName,
    required this.platform,
    required this._accept,
    required this._reject,
  });

  final String fromId;
  final String fromName;
  final String platform;
  final Future<void> Function() _accept;
  final Future<void> Function() _reject;

  Future<void> accept() => _accept();
  Future<void> reject() => _reject();
}

/// An invitation as presented through the client’s incoming request stream.
class KvmIncomingRequest implements IncomingRequest {
  KvmIncomingRequest(
    this.invite, {
    required this.fingerprint,
    required this.sas,
    required this.expiresAt,
    required this.closed,
  });

  final KvmInvite invite;

  @override
  String get controllerId => invite.fromId;
  @override
  String get controllerName => 'Keyboard and mouse sharing · ${invite.fromName}';
  @override
  final String fingerprint;
  @override
  final String sas;
  @override
  final DateTime expiresAt;
  @override
  final Future<void> closed;
  @override
  bool get firstContact => true;
  @override
  Set<Permission> get requestedPermissions => const {
    Permission.input,
    Permission.clipboard,
  };

  @override
  Future<void> approve(Set<Permission> granted) =>
      granted.containsAll(requestedPermissions) ? invite.accept() : invite.reject();

  @override
  Future<void> reject() => invite.reject();
}

/// Shares keyboard, mouse and the clipboard with approved nearby desktops.
abstract class KvmApi {
  Stream<KvmState> get state;
  KvmState get current;
  Future<void> setEnabled(bool on);
  Stream<List<KvmCandidate>> get candidates;
  Future<void> invite(String deviceId);
  Stream<KvmInvite> get invites;
  Future<void> leaveGroup();
  Future<void> removeMember(String deviceId);
  Future<void> setLayout(List<KvmScreen> screens);
  Future<void> setSwapCtrlCommand(String deviceId, bool on);
  Future<void> setReleaseHotkey(String hotkey);

  /// Requires Shift to be held during an edge crossing.
  Future<void> setRequireModifier(bool on);

  /// Changes the physical key mapping to Unicode translation for printable keys.
  Future<void> setTranslatedKeys(bool on) async => throw const KdError(KdErrorCode.kvmUnsupported);

  /// Pass null to return input to this desktop.
  Future<void> switchTo(String? deviceId);
}
