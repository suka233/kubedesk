import 'package:flutter/foundation.dart';

import 'client.dart';
import 'errors.dart';
import 'models.dart';

/// Connection suggestions and local host setup, independent of the viewer API.
abstract interface class ConnectTargets {
  /// Stores a local alias. An empty string clears it.
  Future<void> setRecentAlias(String peerId, String alias);

  /// Pins an existing recent connection above unpinned entries.
  Future<void> setRecentPinned(String peerId, bool pinned);

  /// Finds known IDs and names, with exact matches first.
  Future<List<ConnectCandidate>> resolveConnectTarget(String text);

  /// Changes the local host name. Throws invalidArgument or settingsLocked.
  Future<void> setDeviceName(String name);

  /// Reports the settings and platform conditions for unattended access.
  Future<UnattendedStatus> unattendedStatus();

  /// Changes the Linux system service's experimental DRM capture setting.
  Future<void> setDrmCapture(bool enabled);
}

extension KubeDeskConnectTargets on KubeDeskClient {
  ConnectTargets get connectTargets {
    final client = this;
    if (client is ConnectTargets) return client as ConnectTargets;
    throw const KdError('unsupported', 'Connection targets are unavailable');
  }
}

/// Whether the query matches a whole field or its beginning.
enum ConnectMatchKind { exact, prefix }

/// The field compared with the query.
enum ConnectMatchField { deviceId, alias, deviceName }

@immutable
class ConnectCandidate {
  const ConnectCandidate({
    required this.deviceId,
    required this.label,
    required this.source,
    this.online,
    this.matchKind,
    this.matchField,
    this.platform,
  });

  final String deviceId;
  final String label;

  /// One of id, alias, addressBook, myDevice or recent.
  final String source;
  final bool? online;

  /// Match details supplied by [ConnectTargets.resolveConnectTarget].
  final ConnectMatchKind? matchKind;
  final ConnectMatchField? matchField;

  /// Known platform from the account directory or a prior connection.
  final DevicePlatform? platform;
}

@immutable
class UnattendedStatus {
  const UnattendedStatus({
    required this.hasFixedPassword,
    required this.backgroundAvailable,
    required this.backgroundEnabled,
    required this.permissionsGranted,
    required this.approvalMode,
    this.drmCapture,
    this.readOnly = false,
  });

  final bool hasFixedPassword;
  final bool backgroundAvailable;
  final bool backgroundEnabled;
  final bool permissionsGranted;
  final ApprovalMode approvalMode;

  /// The service setting, or null when the connected service does not expose it.
  final bool? drmCapture;

  /// The service panel does not allow this user to change administrator settings.
  final bool readOnly;
}
