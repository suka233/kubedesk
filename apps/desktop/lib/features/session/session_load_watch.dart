import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'session_displays.dart';
import 'session_streams.dart';

/// Whether a picture has come yet, for the loading screen of a session.
///
/// Native sessions notify when the texture accepts its first frame. Older
/// bridges report decoded frames only in statistics; software sessions have
/// the image itself.
///
/// It also remembers whether the session was up before, so that the loading
/// screen can say "reconnecting", and whether the other side was asked to
/// accept, so that it can show that step.
class SessionLoadWatch extends ChangeNotifier {
  SessionLoadWatch(
    this.session,
    this.live, {
    this.displayId,
    bool approvalSeen = false,
    bool usePresentation = true,
  }) {
    final kind = live.state.value.kind;
    _connected = kind == SessionStateKind.connected;
    _everConnected = _connected;
    _approvalSeen = approvalSeen || kind == SessionStateKind.waitingApproval;
    live.state.addListener(_onState);
    live.stats.addListener(_onPicture);
    live.frames.addListener(_onFrame);
    if (session case final SessionFramePresentation presentation when usePresentation) {
      _presentation = presentation;
      _subscriptions.add(presentation.framePresentationChanges.listen((_) => _onPresentation()));
      if (session.displayAccess case final access?) {
        _subscriptions.addAll([
          access.displayFailures.listen((failure) {
            if (_failedDisplays.add(failure.displayId)) notifyListeners();
          }),
          access.displayRecoveries.listen((id) {
            if (_failedDisplays.remove(id)) notifyListeners();
          }),
          access.displaySubscriptionChanges.listen((ids) {
            _failedDisplays.retainAll(ids);
            notifyListeners();
          }),
        ]);
      }
    }
  }

  final RemoteSession session;
  final SessionLive live;
  final int? displayId;
  SessionFramePresentation? _presentation;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _failedDisplays = <int>{};

  /// Whether the display's failure card should be visible instead of loading.
  bool get displayFailed => _failedDisplays.contains(displayId ?? live.currentDisplay?.id);

  bool _connected = false;
  bool _everConnected = false;
  bool _reconnecting = false;
  bool _approvalSeen = false;
  bool _picture = false;

  /// A frame arrived as an image since the session was last connected.
  bool _frameArrived = false;

  /// The latest frame of the session is from this connection, not from one the
  /// session had before it was lost.
  bool _latestIsCurrent = true;

  /// Whether the session shows a picture of the other computer, since it was
  /// last connected. Once it does, it stays true until the connection is lost.
  bool get pictureReceived {
    if (!_picture) _look();
    return _picture;
  }

  /// A session that was up is being restored: a picture that is not there yet,
  /// or the steps before it.
  bool get reconnecting => _reconnecting;

  /// The other side was asked to accept, and the picture has not come since.
  bool get approvalSeen => _approvalSeen;

  void _onState() {
    final kind = live.state.value.kind;
    switch (kind) {
      case SessionStateKind.connected:
        if (!_connected) {
          _connected = true;
          _everConnected = true;
          _look();
          notifyListeners();
        }
      case SessionStateKind.closed:
        break;
      case SessionStateKind.connecting ||
          SessionStateKind.authenticating ||
          SessionStateKind.waitingApproval:
        if (_everConnected) _reconnecting = true;
        if (kind == SessionStateKind.waitingApproval) _approvalSeen = true;
        if (_connected) {
          _latestIsCurrent = false;
          _failedDisplays.clear();
        }
        _connected = false;
        _picture = false;
        _frameArrived = false;
        notifyListeners();
    }
  }

  void _onFrame() {
    if (!_connected) return;
    _frameArrived = true;
    _onPicture();
  }

  void _onPicture() {
    if (_picture) return;
    _look();
    if (_picture) notifyListeners();
  }

  void _onPresentation() {
    final previouslyShown = _picture;
    _picture = false;
    _look();
    if (_picture != previouslyShown) notifyListeners();
  }

  /// Takes stock of what the session shows now.
  void _look() {
    if (_picture || !_connected) return;
    final stats = live.stats.value;
    final id = displayId;
    final views = SessionDisplayViews.of(session);
    final presentationId =
        id ?? (views?.usesDesktopDisplayTexture == true ? views?.mainDisplayId : null);
    final displayed = _presentation?.hasPresentedFrame(displayId: presentationId);
    final signalled = id == null && presentationId != null && displayed == false
        ? _presentation?.hasPresentedFrame()
        : displayed;
    final decoded = id == null
        ? stats.fps > 0 || stats.decodeMs > 0 || stats.codec.isNotEmpty
        : (stats.displayFps[id] ?? 0) > 0 || stats.displayFrameSizes.containsKey(id);
    final seen =
        signalled ??
        (session.textureId != null
            ? decoded
            : _frameArrived || (_latestIsCurrent && session.latestFrame != null));
    if (!seen) return;
    _picture = true;
    _reconnecting = false;
    _approvalSeen = false;
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    live.state.removeListener(_onState);
    live.stats.removeListener(_onPicture);
    live.frames.removeListener(_onFrame);
    super.dispose();
  }
}
