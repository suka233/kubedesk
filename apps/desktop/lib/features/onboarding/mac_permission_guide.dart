import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

/// The page to restore when the desktop app is reopened.
enum PermissionGuidePage {
  onboarding,
  desktopDialog,
  agentDialog;

  bool get isAgent => this == agentDialog;
}

enum PermissionGuidePhase {
  waitingForSettings,
  dragIntoList,
  enableToggle,
  granted,
  needsRestart,
  settingsClosed,
  installRequired,
  failed,
  ended;

  bool get showsDragSource => this == dragIntoList || this == enableToggle;
}

enum PermissionGuideLocation {
  applications,
  other,
  mountedVolume,
  translocated;

  /// Whether the app has to be moved to Applications before a permission can stick.
  bool get needsInstall => this == mountedVolume || this == translocated;
}

class PermissionGuideResume {
  const PermissionGuideResume(this.page, this.permission);

  factory PermissionGuideResume.fromWire(Map<Object?, Object?> wire) => PermissionGuideResume(
    PermissionGuidePage.values.byName(wire['page'] as String),
    SystemPermission.values.byName(wire['permission'] as String),
  );

  final PermissionGuidePage page;
  final SystemPermission permission;

  Map<String, Object> get wire => {'page': page.name, 'permission': permission.name};
}

/// The macOS grants, any grant awaiting a restart, and the app's install location.
class NativePermissionGuideStatus {
  NativePermissionGuideStatus.fromWire(Map<Object?, Object?> wire)
    : permissions = SystemPermissionStatus(
        applicable: true,
        screenRecording: wire['screenRecording'] as bool,
        accessibility: wire['accessibility'] as bool,
      ),
      _screenRecordingNeedsRestart = wire['screenRecordingNeedsRestart'] as bool,
      _accessibilityNeedsRestart = wire['accessibilityNeedsRestart'] as bool,
      location = PermissionGuideLocation.values.byName(wire['location'] as String),
      installedInApplications = wire['installedInApplications'] as bool,
      canInstall = wire['canInstall'] as bool;

  final SystemPermissionStatus permissions;
  final PermissionGuideLocation location;
  final bool installedInApplications;
  final bool canInstall;
  final bool _screenRecordingNeedsRestart;
  final bool _accessibilityNeedsRestart;

  bool needsRestart(SystemPermission permission) => switch (permission) {
    SystemPermission.screenRecording => _screenRecordingNeedsRestart,
    SystemPermission.accessibility => _accessibilityNeedsRestart,
  };

  bool get anyNeedsRestart => _screenRecordingNeedsRestart || _accessibilityNeedsRestart;
}

/// A phase update can carry the native panel's Flutter view ID.
class PermissionGuideUpdate {
  PermissionGuideUpdate.fromWire(Map<Object?, Object?> wire)
    : guideId = wire['guideId'] as int,
      resume = PermissionGuideResume.fromWire(wire),
      phase = PermissionGuidePhase.values.byName(wire['phase'] as String),
      viewId = wire['viewId'] as int?,
      location = PermissionGuideLocation.values.byName(wire['location'] as String),
      canInstall = wire['canInstall'] as bool,
      status = switch (wire['status']) {
        final Map<Object?, Object?> status => NativePermissionGuideStatus.fromWire(status),
        _ => null,
      },
      message = wire['message'] as String?;

  final int guideId;
  final PermissionGuideResume resume;
  final PermissionGuidePhase phase;
  final int? viewId;
  final PermissionGuideLocation location;
  final bool canInstall;
  final NativePermissionGuideStatus? status;
  final String? message;
}

/// Bridge shared by the permission page and the native panel's Flutter view.
class MacPermissionGuide {
  MacPermissionGuide({
    MethodChannel? channel,
    DesktopMaintenance? Function()? maintenance,
  }) : _channel = channel ?? const MethodChannel('kubedesk/permission-guide'),
       _maintenance = maintenance ?? (() => KubeDeskClient.instance.desktopMaintenance) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static final instance = MacPermissionGuide();

  /// Lets a test stand in for the native client.
  @visibleForTesting
  static bool? debugAvailable;

  static bool get available =>
      debugAvailable ?? (Platform.isMacOS && KubeDeskClient.instance is NativeKubeDeskClient);

  final MethodChannel _channel;
  final DesktopMaintenance? Function() _maintenance;
  final updates = ValueNotifier<PermissionGuideUpdate?>(null);
  final restoredPage = ValueNotifier<PermissionGuideResume?>(null);

  Future<int> start(PermissionGuideResume resume) async =>
      (await _channel.invokeMethod<int>('start', resume.wire))!;

  Future<void> end(int guideId) => _channel.invokeMethod('end', {'guideId': guideId});

  Future<NativePermissionGuideStatus> getStatus(PermissionGuidePage page) async =>
      NativePermissionGuideStatus.fromWire(
        (await _channel.invokeMapMethod<Object?, Object?>('getStatus', {
          'target': page.isAgent ? 'agent' : 'desktop',
        }))!,
      );

  Future<void> restartAndResume(PermissionGuideResume resume) =>
      _channel.invokeMethod('restartAndResume', resume.wire);

  Future<void> installAndRelaunch(PermissionGuideResume resume) =>
      _channel.invokeMethod('installAndRelaunch', resume.wire);

  /// [rect] is in logical pixels with a top-left origin in the panel's Flutter view.
  ///
  /// [label] and [help] are what a screen reader says about the icon the native side draws there,
  /// in the language of the app.
  Future<void> setDragRect(int viewId, Rect? rect, {String? label, String? help}) =>
      _channel.invokeMethod('setDragRect', {
        'viewId': viewId,
        'rect': rect == null
            ? null
            : {'x': rect.left, 'y': rect.top, 'width': rect.width, 'height': rect.height},
        if (rect != null && label != null) 'label': label,
        if (rect != null && help != null) 'help': help,
      });

  /// Loads the one-shot destination before starting the client in a new process.
  Future<void> restoreLaunch() async {
    final wire = await _channel.invokeMapMethod<Object?, Object?>('takeResume');
    if (wire != null) restoredPage.value = PermissionGuideResume.fromWire(wire);
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'phaseChanged':
        updates.value = PermissionGuideUpdate.fromWire(call.arguments as Map<Object?, Object?>);
        return null;
      case 'getAgentStatus':
        final status = await _agent().helperPermissions();
        return {'screenRecording': status.screenRecording, 'accessibility': status.accessibility};
      case 'requestAgentPermission':
        final args = call.arguments as Map<Object?, Object?>;
        await _agent().openHelperSettings(
          SystemPermission.values.byName(args['permission'] as String),
        );
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }

  DesktopMaintenance _agent() =>
      _maintenance() ??
      (throw PlatformException(code: 'agent', message: 'The host helper is unavailable.'));

  void dispose() {
    _channel.setMethodCallHandler(null);
    updates.dispose();
    restoredPage.dispose();
  }
}
