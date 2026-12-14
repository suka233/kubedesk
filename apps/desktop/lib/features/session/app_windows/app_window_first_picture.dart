import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../../l10n/l10n.dart';

/// Says in a few words why the picture of a window of a remote app failed, for the code the
/// session reported for its stream.
String appWindowFailureText(AppLocalizations l, String code) => switch (code) {
  'display_not_found' => l.appWindowFailNotFound,
  'capture_failed' => l.appWindowFailCapture,
  'encode_failed' => l.appWindowFailEncode,
  'decode_failed' => l.appWindowFailDecode,
  'texture_unavailable' => l.appWindowFailTexture,
  _ => l.appWindowFailUnavailable,
};

/// Whether the first picture of a window of a remote app has come, and whether the
/// picture of its stream has failed, for what stands over the window until it has.
///
/// A picture is there once any of what a session says of it says so: the texture of the
/// stream presented a frame, the statistics have decoded frames of the stream, or (where
/// there is no texture) a frame of it arrived as an image. Once it has come it stays: a
/// window that had a picture does not go back to waiting for one when its stream is
/// replaced, or paused and resumed.
///
/// A failure is the session's word for the stream ([DisplayStreamFailure]). It ends when
/// the stream recovers, is no longer subscribed, shows a picture, or is tried again with
/// [retry].
class AppWindowFirstPicture extends ChangeNotifier {
  AppWindowFirstPicture({required this.session, required this.stats}) {
    stats.addListener(_look);
    final access = session.displayAccess;
    if (access != null) {
      _subscriptions
        ..add(access.displayFailures.listen(_onFailure))
        ..add(access.displayRecoveries.listen(_onRecovery))
        ..add(access.displaySubscriptionChanges.listen(_onSubscriptions));
    }
    if (session case final SessionFramePresentation presentation) {
      _subscriptions.add(presentation.framePresentationChanges.listen((_) => _look()));
    }
  }

  final RemoteSession session;
  final ValueListenable<SessionStats> stats;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  StreamSubscription<ui.Image>? _frames;
  int? _stream;
  bool _shown = false;
  String? _failure;
  bool _disposed = false;

  /// The window has had a picture.
  bool get shown => _shown;

  /// The code of the failure of the stream's picture, while it has one.
  String? get failure => _failure;

  /// The stream whose picture the window shows has changed (or is not there yet).
  void follow(int? stream) {
    if (stream == _stream) return;
    _stream = stream;
    if (_failure != null) {
      _failure = null;
      notifyListeners();
    }
    _bindFrames();
    _look();
  }

  /// The person asked for the picture again: the failure is not told until it happens again.
  void retry() {
    if (_failure == null) return;
    _failure = null;
    notifyListeners();
  }

  void _bindFrames() {
    unawaited(_frames?.cancel());
    _frames = null;
    final stream = _stream;
    if (stream == null) return;
    _frames = session.displayAccess?.framesForDisplay(stream)?.listen((_) => _arrived());
  }

  /// A picture of the stream is there: the first one, or the first one after a failure.
  void _arrived() {
    if (_disposed || (_shown && _failure == null)) return;
    _shown = true;
    _failure = null;
    notifyListeners();
  }

  /// Takes stock of what the session says of the stream now.
  void _look() {
    final stream = _stream;
    if (_shown || _disposed || stream == null) return;
    final sizes = stats.value;
    final presented = switch (session) {
      final SessionFramePresentation presentation => presentation.hasPresentedFrame(
        displayId: stream,
      ),
      _ => null,
    };
    if (presented == true ||
        sizes.displayFrameSizes.containsKey(stream) ||
        (sizes.displayFps[stream] ?? 0) > 0 ||
        session.displayAccess?.latestFrameForDisplay(stream) != null) {
      _arrived();
    }
  }

  void _onFailure(DisplayStreamFailure failure) {
    if (failure.displayId != _stream || _disposed) return;
    _failure = failure.code;
    notifyListeners();
  }

  void _onRecovery(int id) {
    if (id != _stream || _disposed) return;
    if (_failure != null) {
      _failure = null;
      notifyListeners();
    }
    _look();
  }

  void _onSubscriptions(List<int> ids) {
    final stream = _stream;
    if (stream == null || _disposed) return;
    if (!ids.contains(stream) && _failure != null) {
      _failure = null;
      notifyListeners();
    }
    _bindFrames();
    _look();
  }

  @override
  void dispose() {
    _disposed = true;
    stats.removeListener(_look);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_frames?.cancel());
    super.dispose();
  }
}
