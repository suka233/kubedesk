import 'dart:ui' as ui;

import 'errors.dart';
import 'files.dart';
import 'models.dart';
import 'second_screen.dart';
import 'workspace.dart';

/// Optional signal that the native texture accepted a frame, without waiting
/// for the periodic decoding statistics.
abstract interface class SessionFramePresentation {
  /// Whether the current texture has a picture. With [displayId], checks the
  /// texture that actually shows that display. Null means a legacy bridge.
  bool? hasPresentedFrame({int? displayId});

  /// Changes to the picture readiness of any texture in this session.
  Stream<void> get framePresentationChanges;
}

/// Pixel size of the picture currently submitted to the texture.
abstract interface class SessionFrameGeometry implements SessionFramePresentation {
  ui.Size? get presentedFrameSize;
}

/// Optional workspace feature exposed by native and mock sessions.
abstract interface class SessionWorkspaceAccess {
  SessionWorkspace? get workspace;
}

/// Workspace access on a session, including older implementations.
extension RemoteSessionWorkspace on RemoteSession {
  SessionWorkspace? get workspace => switch (this) {
    final SessionWorkspaceAccess access => access.workspace,
    _ => null,
  };
}

/// Session capability for local pointer rendering with filtered remote positions.
abstract interface class SessionCursorFollowAccess {
  bool get cursorFollow;
}

extension RemoteSessionCursorFollow on RemoteSession {
  /// Whether the host and controller negotiated cursor echo suppression.
  bool get cursorFollow => switch (this) {
    final SessionCursorFollowAccess access => access.cursorFollow,
    _ => false,
  };
}

/// Optional saving of traffic by a session that stays connected off screen.
abstract interface class SessionBackgroundAccess {
  /// Lets go of held keys and stops picture and sound, or brings back what was on.
  /// The last picture stays on the texture meanwhile.
  Future<void> setBackground(bool background);
}

extension RemoteSessionBackground on RemoteSession {
  Future<void> setBackground(bool background) async => switch (this) {
    final SessionBackgroundAccess access => access.setBackground(background),
    _ => null,
  };
}

/// Session input preferences and the host keyboard input source.
abstract interface class SessionInputMethodAccess {
  bool get macShortcutMapping;
  Future<void> setMacShortcutMapping(bool enabled);

  InputMethodMode get inputMethodMode;
  Future<void> setInputMethodMode(InputMethodMode mode);

  /// The latest reported source, or null when the host has no source to report.
  RemoteInputSource? get remoteInputSource;
  Stream<RemoteInputSource?> get remoteInputSourceChanges;

  /// Requests a source change. Observe [remoteInputSourceChanges] for the result.
  Future<void> switchRemoteInputSource();
}

extension RemoteSessionInputMethods on RemoteSession {
  SessionInputMethodAccess? get _inputMethods => switch (this) {
    final SessionInputMethodAccess access => access,
    _ => null,
  };

  bool get macShortcutMapping => _inputMethods?.macShortcutMapping ?? true;
  Future<void> setMacShortcutMapping(bool enabled) async =>
      _inputMethods?.setMacShortcutMapping(enabled);

  InputMethodMode get inputMethodMode => _inputMethods?.inputMethodMode ?? InputMethodMode.local;
  Future<void> setInputMethodMode(InputMethodMode mode) async =>
      _inputMethods?.setInputMethodMode(mode);

  RemoteInputSource? get remoteInputSource => _inputMethods?.remoteInputSource;
  Stream<RemoteInputSource?> get remoteInputSourceChanges =>
      _inputMethods?.remoteInputSourceChanges ?? const Stream.empty();

  Future<void> switchRemoteInputSource() async => _inputMethods?.switchRemoteInputSource();
}

/// A connection request that needs a decision from the local user.
abstract class IncomingRequest {
  String get controllerName;
  String get controllerId;

  /// Fingerprint of the requesting device, grouped for display.
  String get fingerprint;

  /// Short authentication string; the local user compares it with the one the
  /// remote side shows.
  String get sas;

  /// Whether to show first-contact protections for this approval.
  bool get firstContact;
  Set<Permission> get requestedPermissions;
  DateTime get expiresAt;

  /// Completes when this request is answered, withdrawn, or expires.
  Future<void> get closed;

  Future<void> approve(Set<Permission> granted);
  Future<void> reject();
}

/// Clipboard synchronisation of one session.
abstract class ClipboardSync {
  bool get enabled;
  Stream<bool> get enabledChanges;
  Future<void> setEnabled(bool enabled);

  /// Most recent synchronised item (either direction); null if none yet.
  ClipboardEvent? get last;
  Stream<ClipboardEvent> get events;
}

/// Desktop clipboard support for transferring an item between sessions on focus change.
abstract interface class DesktopClipboardAccess {
  /// Offers the current clipboard item when it came from another connection.
  Future<void> syncClipboardFromOtherSession();
}

/// Optional clipboard content access for sessions that support app management.
abstract interface class AppClipboardSync implements ClipboardSync {
  bool get appManaged;
  Stream<ClipboardContent> get incoming;
  Future<void> send(ClipboardContent content);
}

extension ClipboardSyncContent on ClipboardSync {
  AppClipboardSync? get _appClipboard => switch (this) {
    final AppClipboardSync clipboard => clipboard,
    _ => null,
  };

  /// Whether the app reads and writes this device's system clipboard.
  bool get appManaged => _appClipboard?.appManaged ?? false;

  /// Remote text and PNG items for the app to apply. Listen before enabling sync.
  Stream<ClipboardContent> get incoming => _appClipboard?.incoming ?? const Stream.empty();

  /// Sends a local text or PNG item when app-managed sync is enabled and allowed.
  Future<void> send(ClipboardContent content) async {
    final clipboard = _appClipboard;
    if (clipboard == null || !clipboard.appManaged) {
      throw const KdError('unsupported', 'Clipboard content is managed by the platform');
    }
    await clipboard.send(content);
  }
}

/// Text chat inside one session.
abstract class Chat {
  /// Messages so far, oldest first.
  List<ChatMessage> get messages;

  /// Emits the full list whenever it changes.
  Stream<List<ChatMessage>> get changes;
  Future<void> send(String text);
}

/// One remote-control session (controller side).
abstract class RemoteSession {
  String get sessionId;
  String get peerId;
  String get peerName;

  /// Whether this authenticated peer can also present a second screen.
  bool get peerCanBeSecondScreen;
  Stream<bool> get peerSecondScreenChanges;
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side});

  /// Platform reported by the peer, or [DevicePlatform.unknown] if unavailable.
  DevicePlatform get peerPlatform;

  /// Whether this connection wrote or updated a locally saved fixed password.
  bool get passwordSaved;

  /// Short authentication string shown in the session status.
  String get sas;

  Stream<SessionState> get state;
  SessionState get currentState;
  Stream<SessionStats> get stats;
  SessionStats get currentStats;

  Stream<List<RemoteDisplay>> get displays;
  List<RemoteDisplay> get currentDisplays;
  int? get activeDisplayId;

  /// Emits whenever [activeDisplayId] changes.
  Stream<int?> get activeDisplayChanges;

  /// Native texture of the remote screen; null when [frames] is used.
  int? get textureId;

  /// Fallback frame source (mock or software path).
  Stream<ui.Image>? get frames;

  /// Latest frame delivered on [frames], so a view that attaches late (for
  /// example after the tab moved to another window) can paint immediately.
  ///
  /// The session owns every image it emits and disposes one only after the
  /// next frame has replaced it plus one more. Consumers must not dispose
  /// images and should read this getter at paint time.
  ui.Image? get latestFrame;
  Stream<RemoteCursor> get cursor;
  RemoteCursor get currentCursor;

  Future<void> selectDisplay(int displayId);
  Future<void> setQuality(QualityPreset preset);
  QualityPreset get quality;
  Future<void> setViewOnly(bool viewOnly);
  bool get viewOnly;
  Stream<bool> get viewOnlyChanges;
  KeyboardMode get keyboardMode;
  Future<void> setKeyboardMode(KeyboardMode mode);

  /// Mouse and keyboard input. Coordinates are pixels inside the active
  /// remote display, or inside the current workspace window when selected.
  void sendMouseMove(double x, double y);
  void sendMouseButton(MouseButton button, bool down);
  void sendMouseWheel(double dx, double dy, {bool pixels = true});

  /// Sends pixels with the same direction as [sendMouseWheel].
  ///
  /// Send contact phases in order, including zero-delta boundaries. If the
  /// controller animates inertia, send its momentum deltas one frame at a time
  /// after contact ends. Omitted phases are ordinary pixel scrolling.
  void sendScroll(
    double dx,
    double dy, {
    ScrollPhase? phase,
    MomentumPhase? momentum,
  });

  /// [hidUsage] is the USB HID usage (`PhysicalKeyboardKey.usbHidUsage`).
  void sendKey(int hidUsage, bool down, {String? character});

  /// Text committed by the local input method. Ignored in remote mode.
  void sendText(String text);
  Future<void> sendCtrlAltDel();
  Future<void> releaseAllKeys();

  ClipboardSync get clipboard;
  FileTransfer get files;
  Chat get chat;

  Future<void> close();
}
