import 'dart:ui' as ui;

import 'client.dart';
import 'models.dart';
import 'session.dart';

/// Why a subscribed display stopped producing frames.
class DisplayStreamFailure {
  const DisplayStreamFailure(this.displayId, this.code);

  final int displayId;
  final String code;
}

/// Display subscriptions and individual sources for windows and tiled views.
abstract interface class SessionDisplayAccess {
  bool get supportsMultipleDisplays;
  bool get canAddVirtualDisplay;
  Stream<bool> get virtualDisplayAvailabilityChanges;

  /// Current IDs in presentation order. The first ID is the main display.
  List<int> get subscribedDisplayIds;
  Stream<List<int>> get displaySubscriptionChanges;
  Future<void> subscribeDisplays(List<int> displayIds);

  int? textureIdForDisplay(int displayId);
  Stream<Map<int, int>> get displayTextureChanges;
  Stream<ui.Image>? framesForDisplay(int displayId);
  ui.Image? latestFrameForDisplay(int displayId);
  Stream<DisplayStreamFailure> get displayFailures;

  /// Emits a display ID when its first frame arrives after a reported failure.
  Stream<int> get displayRecoveries;

  /// Adds a display to the host inventory and returns its session-local ID.
  /// The current subscription stays in place.
  Future<int> addVirtualDisplay({required int width, required int height});
  Future<void> removeVirtualDisplay(int displayId);

  /// Moves the remote pointer in physical pixels within the named display.
  void sendMouseMoveToDisplay(int displayId, double x, double y);
}

/// Display subscriptions whose local textures can hold a paused picture.
abstract interface class SessionDisplayTextureRetention implements SessionDisplayAccess {
  /// Keeps the last submitted pictures of [retainTextures] while their streams
  /// are paused. A subsequent subscription can reuse those textures.
  @override
  Future<void> subscribeDisplays(List<int> displayIds, {Set<int>? retainTextures});
}

extension RemoteSessionDisplays on RemoteSession {
  SessionDisplayAccess? get displayAccess => switch (this) {
    final SessionDisplayAccess access => access,
    _ => null,
  };
}

/// Physical pixel geometry already computed by the controller.
class MatchWindowSize {
  const MatchWindowSize({
    required this.width,
    required this.height,
    required this.hiDpi,
    required this.maxWidth,
    required this.maxHeight,
  });

  final int width;
  final int height;
  final bool hiDpi;
  final int maxWidth;
  final int maxHeight;
}

/// Current window matching state. The display is present for an active match.
class MatchWindowState {
  const MatchWindowState({
    this.supported = false,
    this.multiDisplay = false,
    this.available = false,
    this.display,
    this.unavailableCode,
    this.failureCode,
    this.occupantParticipantId,
    this.takenOverByParticipantId,
  });

  final bool supported;

  /// Whether the session negotiated concurrent display subscriptions during a match.
  final bool multiDisplay;

  final bool available;
  final MatchedDisplay? display;

  /// Current eligibility failure, if the host reported one.
  final String? unavailableCode;

  /// Last unsuccessful request or forced end. Cleared after a successful operation.
  final String? failureCode;

  /// The other participant holding the match, if the host can identify them.
  final int? occupantParticipantId;

  /// Who took over this session's match. Cleared when this session matches again.
  final int? takenOverByParticipantId;

  bool get enabled => display != null;
}

/// Window matching operations on a session's display controls.
abstract interface class MatchWindowAccess {
  MatchWindowState get matchWindowState;
  Stream<MatchWindowState> get matchWindowChanges;
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size);

  /// Starts a match, taking over the current match if the host grants this viewer control.
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size);

  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size);
  Future<void> endMatchWindow();
}

extension SessionDisplayMatchWindow on SessionDisplayAccess {
  MatchWindowAccess? get matchWindow => switch (this) {
    final MatchWindowAccess access => access,
    _ => null,
  };
}

/// Local host-panel control over a display owned by an incoming session.
abstract interface class HostVirtualDisplayAccess {
  Future<void> removeHostVirtualDisplay(String sessionId, int displayId);
}

extension KubeDeskHostVirtualDisplays on KubeDeskClient {
  HostVirtualDisplayAccess? get hostVirtualDisplayAccess => switch (this) {
    final HostVirtualDisplayAccess access => access,
    _ => null,
  };
}

/// Global shortcut shown to the person at the Mac while window matching is active.
const macosMatchWindowRestoreShortcut = '⌃⌥⌘R';

/// Ends window matching from the local host panel.
abstract interface class HostMatchWindowAccess {
  Future<void> endHostMatchWindow(String sessionId);
}

extension KubeDeskHostMatchWindow on KubeDeskClient {
  HostMatchWindowAccess? get hostMatchWindowAccess => switch (this) {
    final HostMatchWindowAccess access => access,
    _ => null,
  };
}
