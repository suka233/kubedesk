import 'dart:typed_data';

import 'package:kd_bridge/kd_bridge.dart';

import '../../../util/labels.dart' show nameOrId;
import '../../../windowing/desktop_integration.dart';
import '../../connect/saved_password.dart' show isDeviceId;

/// What tells one app on one other computer, in a link: the app's identifier, or its
/// name where the other computer gave none.
String appKeyOf(WorkspaceApp app) {
  final identifier = app.identifier;
  return identifier == null || identifier.isEmpty ? app.name : identifier;
}

/// The link that opens [appKey] on [peerId], or null where either cannot be written
/// in one (a slash in a name, nothing at all).
Uri? tryBuildAppLink(String peerId, String appKey) {
  try {
    return buildAppLink(peerId, appKey);
  } on ArgumentError {
    return null;
  }
}

/// One app of one other computer, as the shortcuts, the tray and the notifications
/// name it.
class AppTarget {
  const AppTarget({
    required this.peerId,
    required this.deviceName,
    required this.appKey,
    required this.appName,
    this.iconPng,
  });

  /// The app [app] of the computer of [session].
  factory AppTarget.of(RemoteSession session, WorkspaceApp app, {String? deviceName}) => AppTarget(
    peerId: session.peerId,
    deviceName: deviceName ?? nameOrId(session.peerName, session.peerId),
    appKey: appKeyOf(app),
    appName: app.name,
    iconPng: app.iconPng,
  );

  final String peerId;
  final String deviceName;
  final String appKey;
  final String appName;
  final Uint8List? iconPng;

  /// The link that opens the app; null where it cannot be made.
  Uri? get link => tryBuildAppLink(peerId, appKey);

  /// Shortcuts and links only make sense for a computer that is told by its ID.
  bool get canLink => link != null && isDeviceId(peerId);

  @override
  bool operator ==(Object other) =>
      other is AppTarget &&
      other.peerId == peerId &&
      other.appKey == appKey &&
      other.appName == appName &&
      other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(peerId, appKey, appName, deviceName);
}

/// Whether [a] and [b] are the same computer: IDs are not told apart by case or
/// the space around them.
bool samePeer(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();
