import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/onboarding/mac_permission_guide.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';

/// Stands in for the native side of the permission guide: answers the calls of
/// [MacPermissionGuide.instance] and pushes phase updates to it.
class FakeNativeGuide {
  FakeNativeGuide(this._messenger) {
    MacPermissionGuide.debugAvailable = true;
    _messenger.setMockMethodCallHandler(channel, _handle);
  }

  static const channel = MethodChannel('kubedesk/permission-guide');

  final TestDefaultBinaryMessenger _messenger;

  /// What `getStatus` answers for the desktop app and the background agent.
  Map<String, Object> desktop = status();
  Map<String, Object> agent = status();

  final calls = <MethodCall>[];

  /// Called with the wire form of the rectangle each time the panel reports its icon slot.
  void Function(Object? rect)? onDragRect;
  Object? startError;
  Object? restartError;
  int guideId = 0;

  Iterable<MethodCall> called(String method) => calls.where((c) => c.method == method);

  void dispose() {
    MacPermissionGuide.debugAvailable = null;
    MacPermissionGuide.instance.updates.value = null;
    _messenger.setMockMethodCallHandler(channel, null);
  }

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getStatus':
        return (call.arguments as Map)['target'] == 'agent' ? agent : desktop;
      case 'setDragRect':
        onDragRect?.call((call.arguments as Map)['rect']);
        return null;
      case 'restartAndResume':
        if (restartError != null) throw restartError!;
        return null;
      case 'start':
        if (startError != null) throw startError!;
        return ++guideId;
      default:
        return null;
    }
  }

  /// A `getStatus` answer.
  static Map<String, Object> status({
    bool screenRecording = false,
    bool accessibility = false,
    bool screenRecordingNeedsRestart = false,
    bool accessibilityNeedsRestart = false,
    String location = 'applications',
    bool canInstall = false,
  }) => {
    'screenRecording': screenRecording,
    'accessibility': accessibility,
    'screenRecordingNeedsRestart': screenRecordingNeedsRestart,
    'accessibilityNeedsRestart': accessibilityNeedsRestart,
    'installedInApplications': location == 'applications',
    'location': location,
    'canInstall': canInstall,
  };

  /// Sends a `phaseChanged` event for the guide that was started last.
  Future<void> push(
    PermissionGuidePhase phase, {
    PermissionGuidePage page = PermissionGuidePage.onboarding,
    SystemPermission permission = SystemPermission.screenRecording,
    int? viewId,
    String location = 'applications',
    bool canInstall = false,
    Map<String, Object>? withStatus,
    String? message,
  }) async {
    final event = channel.codec.encodeMethodCall(
      MethodCall('phaseChanged', {
        'page': page.name,
        'permission': permission.name,
        'guideId': guideId,
        'phase': phase.name,
        'viewId': viewId,
        'location': location,
        'canInstall': canInstall,
        'status': withStatus,
        'message': message,
      }),
    );
    await _messenger.handlePlatformMessage(channel.name, event, (_) {});
  }
}

/// Installs a workspace without sessions, which the restart and the copy check.
Future<void> installIdleWorkspace() async {
  final host = FakeWindowHost()..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720));
  final workspace = Workspace(host: host);
  Workspace.instance = workspace;
  await workspace.init();
}

/// A `phaseChanged` event as the app receives it, with a panel view when [viewId] is set.
PermissionGuideUpdate guideUpdate(
  PermissionGuidePhase phase, {
  PermissionGuidePage page = PermissionGuidePage.onboarding,
  SystemPermission permission = SystemPermission.screenRecording,
  String location = 'other',
  bool canInstall = false,
  bool restartPending = false,
  int? viewId = 0,
}) => PermissionGuideUpdate.fromWire({
  'page': page.name,
  'permission': permission.name,
  'guideId': 1,
  'phase': phase.name,
  'viewId': viewId,
  'location': location,
  'canInstall': canInstall,
  'status': restartPending
      ? FakeNativeGuide.status(screenRecording: true, screenRecordingNeedsRestart: true)
      : null,
  'message': null,
});
