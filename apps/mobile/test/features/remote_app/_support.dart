import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

const kApps = [
  WorkspaceApp(id: 1, name: 'Safari', running: true, launchable: true, identifier: 'app.safari'),
  WorkspaceApp(id: 2, name: '微信', running: true, launchable: true, identifier: 'app.wechat'),
  WorkspaceApp(id: 3, name: 'Notes', running: false, launchable: true, identifier: 'app.notes'),
  WorkspaceApp(id: 4, name: 'Helper', running: false, launchable: false),
];

const kWindows = {
  1: [
    AppViewWindowChoice(windowId: 11, title: 'Release notes'),
    AppViewWindowChoice(windowId: 12, title: 'Weekly plan'),
  ],
};

/// The people on the Mac. While [stays] is set, somebody who is disconnected does not go.
class AppRoom extends MockSessionCollaboration {
  AppRoom() : super(viewerName: 'You', platform: CollaborationPlatform.android);

  bool stays = false;

  @override
  Future<void> disconnectParticipant(int participantId) async {
    if (!stays) return super.disconnectParticipant(participantId);
  }
}

/// A Mac that shows single applications to a phone, or, without [windows], one too old for it.
/// [occupantName] uses Notes there; [trusted] says whether this phone may disconnect them, null
/// that the Mac lets nobody do so.
class AppSession extends MockRemoteSession implements AppViewInputAccess {
  AppSession({
    Map<int, List<AppViewWindowChoice>>? windows = kWindows,
    String? occupantName,
    bool? trusted,
    String? failureCode,
    DevicePlatform platform = DevicePlatform.android,
  }) : super(
         sessionId: 'apps',
         peerId: 'mac-mini',
         peerName: 'Mac mini',
         peerPlatform: DevicePlatform.macos,
         collaboration: AppRoom(),
         options: MockOptions(
           platform: platform,
           animate: false,
           stepDelay: Duration.zero,
           appView: MockAppViewOptions(
             apps: kApps,
             windowChoices: windows,
             occupantName: occupantName,
             failureCode: failureCode,
           ),
         ),
       ) {
    room.simulateDisconnectPermission(trusted);
    // Only somebody trusted hears what the others use.
    if (appViewState.occupantParticipantId case final id? when trusted ?? false) {
      room.simulateUse(id, remoteApps: ['Notes']);
    }
  }

  AppRoom get room => mockCollaboration as AppRoom;

  Iterable<String> get people => room.state.participants.map((p) => p.displayName);

  /// The Mac has not said yet that it can show applications.
  bool silent = false;

  @override
  AppViewState get appViewState {
    if (silent) return const AppViewState();
    final state = super.appViewState;
    if (resizeFailure == null || state.active) return state;
    return AppViewState(
      supported: state.supported,
      windowChoiceSupported: state.windowChoiceSupported,
      available: state.available,
      failureCode: resizeFailure,
      endReason: state.endReason,
    );
  }

  final caret = ValueNotifier<AppViewCaret?>(null);

  /// Sizes the host was asked for, starts and resizes alike.
  final List<MatchWindowSize> sizes = [];

  /// Holds the next start until it is completed.
  Completer<void>? hold;

  /// Holds the next change of the size likewise.
  Completer<void>? holdResize;

  /// Why the Mac cannot change the size, which ends the application there.
  String? resizeFailure;

  RemoteDisplay get shown => currentDisplays.singleWhere((d) => d.id == subscribedDisplayIds.first);

  bool get showsApp => shown.kind == RemoteDisplayKind.appView;

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    await hold?.future;
    sizes.add(size);
    return super.startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) async {
    sizes.add(size);
    await holdResize?.future;
    if (resizeFailure case final code?) {
      simulateAppViewEnd(AppViewEndReason.failed);
      throw KdError(code, 'The size did not change');
    }
    return super.resizeAppView(size, appViewId: appViewId);
  }

  /// The text cursor of the application, in pixels of its screen.
  void moveCaret(Offset at) => caret.value = (
    displayId: shown.id,
    windowId: 0,
    rect: at & const Size(2, 32),
  );

  @override
  AppViewInputDetails get appViewInput => _Details(caret);
}

class _Details implements AppViewInputDetails {
  _Details(this.caret);

  @override
  final ValueListenable<AppViewCaret?> caret;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
