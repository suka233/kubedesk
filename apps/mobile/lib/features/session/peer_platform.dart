import 'package:kd_bridge/kd_bridge.dart';

/// Whether the computer on the other side of [session] is a Mac.
bool peerIsMac(RemoteSession session) => session.peerPlatform == DevicePlatform.macos;
