import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:kd_bridge/native.dart';

const _appLinkPrefix = 'kubedesk://app/';
final _encodedComponent = RegExp(r'^(?:[A-Za-z0-9._~-]|%[0-9A-Fa-f]{2})+$');
final _invalidIdentifier = RegExp(r'[/\\\x00-\x1f\x7f]');

/// Parses a remote application link and canonicalizes both path components.
Uri? parseAppLink(String text) {
  if (!text.startsWith(_appLinkPrefix) || text.length > 4096) return null;
  final parts = text.substring(_appLinkPrefix.length).split('/');
  if (parts.length != 2 || parts.any((part) => !_encodedComponent.hasMatch(part))) {
    return null;
  }
  try {
    return buildAppLink(Uri.decodeComponent(parts.first), Uri.decodeComponent(parts.last));
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// Builds a link from a device ID and an application identifier.
Uri buildAppLink(String deviceId, String appId) {
  String encode(String id) {
    if (id.isEmpty || id == '.' || id == '..' || _invalidIdentifier.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Invalid remote application link component');
    }
    return utf8.encode(id).map((byte) {
      final char = String.fromCharCode(byte);
      return byte < 128 && _encodedComponent.hasMatch(char)
          ? char
          : '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}';
    }).join();
  }

  final link = '$_appLinkPrefix${encode(deviceId)}/${encode(appId)}';
  if (link.length > 4096) throw ArgumentError('Remote application link exceeds 4096 bytes');
  return Uri.parse(link);
}

String _wireLink(Uri link) =>
    parseAppLink(link.toString())?.toString() ?? (throw ArgumentError.value(link, 'link'));

/// An action in the status menu, or a separator between adjacent actions.
class TrayItem {
  const TrayItem({required this.label, required this.id, this.enabled = true}) : separator = false;

  const TrayItem.separator() : label = '', id = '', enabled = false, separator = true;

  final String label;
  final String id;
  final bool enabled;
  final bool separator;

  Map<String, Object> _toWire() => {
    'label': label,
    'id': id,
    'enabled': enabled,
    'separator': separator,
  };
}

/// Shell metadata for the top-level windows of a remote application.
class AppGroup {
  const AppGroup({required this.id, required this.name, this.iconPng, required this.relaunchLink});

  /// The caller's group identifier. The shell derives its identity from [relaunchLink].
  final String id;
  final String name;
  final Uint8List? iconPng;
  final Uri relaunchLink;
}

/// A native notification whose click is reported using [id].
class DesktopNotification {
  const DesktopNotification({
    required this.id,
    required this.title,
    required this.body,
    this.iconPng,
  });

  final String id;
  final String title;
  final String body;
  final Uint8List? iconPng;
}

/// A launcher for one app on one device. [name] is the complete display name.
class AppShortcut {
  const AppShortcut({required this.name, this.iconPng, required this.link, this.desktop = false});

  final String name;
  final Uint8List? iconPng;
  final Uri link;
  final bool desktop;

  Map<String, Object?> _toWire() => {
    'name': name,
    'iconPng': iconPng,
    'link': _wireLink(link),
    'desktop': desktop,
  };
}

/// Native integration for the Windows and macOS desktop runners.
abstract class DesktopIntegration {
  Future<void> setTrayMenu(List<TrayItem> items);
  Stream<String> get trayActions;
  Future<void> setKeepInTray(bool value);
  Future<void> setWindowGroup(int viewId, AppGroup group);
  Future<void> setBadge(int viewId, String? label);
  Future<void> showNotification(DesktopNotification notification);
  Stream<String> get notificationClicks;
  Future<void> createShortcut(AppShortcut shortcut);
  Future<void> removeShortcut(AppShortcut shortcut);

  /// Incoming app links, including links that launched the process.
  Stream<Uri> get openLinks;
}

/// Method and event channel implementation for the single desktop engine.
class NativeDesktopIntegration implements DesktopIntegration {
  NativeDesktopIntegration._();

  /// Access after initializing the Flutter binding.
  static final instance = NativeDesktopIntegration._();
  static const _methods = MethodChannel('kubedesk/desktop');

  @override
  final trayActions = const EventChannel(
    'kubedesk/desktop/trayActions',
  ).receiveBroadcastStream().where((event) => event is String).cast<String>();

  @override
  final notificationClicks = const EventChannel(
    'kubedesk/desktop/notificationClicks',
  ).receiveBroadcastStream().where((event) => event is String).cast<String>();

  @override
  final openLinks = const EventChannel('kubedesk/desktop/openAppLink')
      .receiveBroadcastStream()
      .map((event) {
        final link = event is String ? parseAppLink(event) : null;
        if (link == null) NativeKubeDeskClient.logAppView('event=link_parse status=invalid');
        return link;
      })
      .where((uri) => uri != null)
      .cast<Uri>();

  @override
  Future<void> setTrayMenu(List<TrayItem> items) =>
      _methods.invokeMethod<void>('setTrayMenu', items.map((item) => item._toWire()).toList());

  @override
  Future<void> setKeepInTray(bool value) => _methods.invokeMethod<void>('setKeepInTray', value);

  @override
  Future<void> setWindowGroup(int viewId, AppGroup group) async =>
      _methods.invokeMethod<void>('setWindowGroup', {
        'viewId': viewId,
        'id': group.id,
        'name': group.name,
        'iconPng': group.iconPng,
        'relaunchLink': _wireLink(group.relaunchLink),
      });

  @override
  Future<void> setBadge(int viewId, String? label) =>
      _methods.invokeMethod<void>('setBadge', {'viewId': viewId, 'label': label});

  @override
  Future<void> showNotification(DesktopNotification notification) =>
      _methods.invokeMethod<void>('showNotification', {
        'id': notification.id,
        'title': notification.title,
        'body': notification.body,
        'iconPng': notification.iconPng,
      });

  @override
  Future<void> createShortcut(AppShortcut shortcut) async =>
      _methods.invokeMethod<void>('createShortcut', shortcut._toWire());

  @override
  Future<void> removeShortcut(AppShortcut shortcut) async =>
      _methods.invokeMethod<void>('removeShortcut', shortcut._toWire());
}
