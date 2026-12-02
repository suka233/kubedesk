import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../l10n/l10n.dart';
import 'format.dart';

/// Session permissions the host can toggle. Camera access is approved for
/// each camera stream instead, so it is never part of a session's grants.
final List<SessionPermission> sessionTogglePermissions = [
  for (final p in SessionPermission.values)
    if (p != SessionPermission.camera) p,
];

/// Icon for the operating system of a device.
IconData platformIcon(DevicePlatform p) => switch (p) {
  DevicePlatform.windows => Icons.window_rounded,
  DevicePlatform.macos => Icons.laptop_mac_rounded,
  DevicePlatform.linux => Icons.terminal_rounded,
  DevicePlatform.android => Icons.phone_android_rounded,
  DevicePlatform.ios => Icons.phone_iphone_rounded,
  DevicePlatform.web => Icons.language_rounded,
  DevicePlatform.unknown => Icons.devices_other_rounded,
};

/// Localised name of the operating system of a device.
String platformLabel(BuildContext context, DevicePlatform p) => platformName(context.l10n, p);

/// Like [platformLabel] without a context.
String platformName(AppLocalizations l, DevicePlatform p) => switch (p) {
  DevicePlatform.windows => l.platformWindows,
  DevicePlatform.macos => l.platformMacos,
  DevicePlatform.linux => l.platformLinux,
  DevicePlatform.android => l.platformAndroid,
  DevicePlatform.ios => l.platformIos,
  DevicePlatform.web => l.platformWeb,
  DevicePlatform.unknown => l.platformUnknown,
};

/// Localised name of a session permission.
String permissionLabel(BuildContext context, Permission p) {
  final l = context.l10n;
  return switch (p) {
    Permission.view => l.permissionView,
    Permission.input => l.permissionInput,
    Permission.clipboard => l.permissionClipboard,
    Permission.file => l.permissionFile,
    Permission.audio => l.permissionAudio,
    Permission.voice => l.permissionVoice,
    Permission.terminal => l.permissionTerminal,
    Permission.tunnel => l.permissionTunnel,
    Permission.restart => l.permissionRestart,
    Permission.agent => l.permissionAgent,
  };
}

/// Icon for a session permission.
IconData permissionIcon(Permission p) => switch (p) {
  Permission.view => Icons.visibility_outlined,
  Permission.input => Icons.mouse_outlined,
  Permission.clipboard => Icons.content_paste_rounded,
  Permission.file => Icons.folder_open_rounded,
  Permission.audio => Icons.volume_up_outlined,
  Permission.voice => Icons.mic_outlined,
  Permission.terminal => Icons.terminal_rounded,
  Permission.tunnel => Icons.swap_horiz_rounded,
  Permission.restart => Icons.restart_alt_rounded,
  Permission.agent => Icons.smart_toy_outlined,
};

/// Localised name of one switchable session grant.
String sessionPermissionLabel(AppLocalizations l, SessionPermission p) => switch (p) {
  SessionPermission.view => l.sessionPermView,
  SessionPermission.input => l.sessionPermInput,
  SessionPermission.clipboardRead => l.sessionPermClipboardRead,
  SessionPermission.clipboardWrite => l.sessionPermClipboardWrite,
  SessionPermission.fileRead => l.sessionPermFileRead,
  SessionPermission.fileWrite => l.sessionPermFileWrite,
  SessionPermission.audio => l.sessionPermAudio,
  SessionPermission.voice => l.permissionVoice,
  SessionPermission.camera => l.permissionCamera,
  SessionPermission.restart => l.sessionPermRestart,
  SessionPermission.privacy => l.sessionPermPrivacy,
  SessionPermission.chat => l.sessionPermChat,
  SessionPermission.annotation => l.sessionPermAnnotation,
  SessionPermission.terminal => l.sessionPermTerminal,
  SessionPermission.tunnel => l.sessionPermTunnel,
};

/// Icon for one switchable session grant.
IconData sessionPermissionIcon(SessionPermission p) => switch (p) {
  SessionPermission.view => Icons.visibility_outlined,
  SessionPermission.input => Icons.mouse_outlined,
  SessionPermission.clipboardRead => Icons.content_paste_go_rounded,
  SessionPermission.clipboardWrite => Icons.content_paste_rounded,
  SessionPermission.fileRead => Icons.file_download_outlined,
  SessionPermission.fileWrite => Icons.file_upload_outlined,
  SessionPermission.audio => Icons.volume_up_outlined,
  SessionPermission.voice => Icons.mic_outlined,
  SessionPermission.camera => Icons.videocam_outlined,
  SessionPermission.restart => Icons.restart_alt_rounded,
  SessionPermission.privacy => Icons.hide_image_outlined,
  SessionPermission.chat => Icons.chat_bubble_outline_rounded,
  SessionPermission.annotation => Icons.draw_outlined,
  SessionPermission.terminal => Icons.terminal_rounded,
  SessionPermission.tunnel => Icons.swap_horiz_rounded,
};

/// Whether [name] says something more than the device's own [id]: a name that
/// is empty, or only repeats the ID (ignoring spaces and case), does not.
bool hasDistinctName(String name, String id) {
  String plain(String v) => v.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  final n = plain(name);
  return n.isNotEmpty && n != plain(id);
}

/// The name to show for a device whose reported [name] may be missing or just
/// its [id]: the name itself when it is a real one, otherwise a plain
/// description such as "Windows device". Used where the ID is shown on a line
/// of its own, so the two lines never say the same thing.
String deviceDisplayName(
  AppLocalizations l, {
  required String name,
  required String id,
  DevicePlatform platform = DevicePlatform.unknown,
}) {
  if (hasDistinctName(name, id)) return name.trim();
  return platform == DevicePlatform.unknown
      ? l.deviceUnnamed
      : l.deviceUnnamedPlatform(platformName(l, platform));
}

/// A name for where the ID is not shown next to it (tab titles): the name, or
/// the ID when the name adds nothing.
String nameOrId(String name, String id) => hasDistinctName(name, id) ? name.trim() : id;

/// Icon for what a controlling person is doing on this computer.
IconData hostActivityIcon(HostActivityKind kind) => switch (kind) {
  HostActivityKind.input => Icons.mouse_outlined,
  HostActivityKind.clipboard => Icons.content_paste_rounded,
  HostActivityKind.fileTransfer => Icons.folder_open_rounded,
  HostActivityKind.terminal => Icons.terminal_rounded,
};

/// Short description of what a controlling person is doing on this computer.
String hostActivityLabel(AppLocalizations l, HostActivityKind kind) => switch (kind) {
  HostActivityKind.input => l.hostActivityInput,
  HostActivityKind.clipboard => l.hostActivityClipboard,
  HostActivityKind.fileTransfer => l.hostActivityFile,
  HostActivityKind.terminal => l.hostActivityTerminal,
};

/// Full name of how a session's media travels. A direct path says which kind
/// it is when [route] is known, and is plainly "Direct" when it is not.
String linkPathLabel(AppLocalizations l, LinkPath path, {DirectRoute? route}) => switch (path) {
  LinkPath.direct => switch (route) {
    DirectRoute.lan => l.sessionPathLan,
    DirectRoute.internet => l.sessionPathInternet,
    DirectRoute.overlay => l.sessionPathOverlay,
    null => l.sessionPathDirect,
  },
  LinkPath.relayQuic => l.sessionPathRelayQuic,
  LinkPath.relayWs => l.sessionPathRelayWs,
};

/// Shorter name of the path for tight places such as the status pill: it is
/// the kind of a direct path, and the full name of a relay.
String linkPathShortLabel(AppLocalizations l, LinkPath path, {DirectRoute? route}) =>
    switch (path) {
      LinkPath.direct => switch (route) {
        DirectRoute.lan => l.sessionPathLanShort,
        DirectRoute.internet => l.sessionPathInternetShort,
        DirectRoute.overlay => l.sessionPathOverlayShort,
        null => l.sessionPathDirect,
      },
      LinkPath.relayQuic => l.sessionPathRelayQuic,
      LinkPath.relayWs => l.sessionPathRelayWs,
    };

/// One sentence on what the path means for the picture and for speed.
String linkPathHint(AppLocalizations l, LinkPath path, {DirectRoute? route}) => switch (path) {
  LinkPath.direct => switch (route) {
    DirectRoute.lan => l.sessionPathHintLan,
    DirectRoute.internet => l.sessionPathHintInternet,
    DirectRoute.overlay => l.sessionPathHintOverlay,
    null => l.sessionPathHintDirect,
  },
  LinkPath.relayQuic => l.sessionPathHintRelayQuic,
  LinkPath.relayWs => l.sessionPathHintRelayWs,
};

/// How an incoming session's media travels, in the words of the host panel:
/// the kind of a direct path, or just "Via relay".
String hostPathLabel(AppLocalizations l, LinkPath path, {DirectRoute? route}) =>
    path != LinkPath.direct
    ? l.hostPathRelay
    : (route == null ? l.hostPathDirect : linkPathLabel(l, path, route: route));

/// A byte count that stays in one piece when a line breaks: `12.3 MB`, never
/// `12.3` and `MB` on two lines.
String trafficFigure(int bytes) => formatBytes(bytes).replaceAll(' ', '\u00A0');

/// Bytes sent and received in a session, such as `↑ 12.3 MB  ↓ 1.24 GB`. A
/// line may break between the two figures and nowhere else.
String trafficText(AppLocalizations l, {required int sent, required int received}) =>
    l.sessionTrafficValue(trafficFigure(sent), trafficFigure(received));

/// The same figures as [trafficText], in words for a screen reader.
String trafficSpoken(AppLocalizations l, {required int sent, required int received}) =>
    l.sessionTrafficSpoken(formatBytes(sent), formatBytes(received));
