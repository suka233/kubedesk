import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// The camera interface of the running client, or null where there is none (or
/// no client has been set, as in a widget under test).
CameraClient? currentCameraClient() {
  try {
    return KubeDeskClient.instance.camera;
  } on Error {
    return null;
  }
}

/// The other computer's camera on one session, as the interface sees it: what
/// the core says about the request and the picture, the cameras that were
/// listed, and what became of the latest request.
///
/// There is one per controller session, shared by the entry in the toolbar and
/// the tab that shows the picture (which may sit in another window), so they
/// never disagree. It lives as long as the camera interface of the session does.
class CameraLive extends ChangeNotifier {
  CameraLive._(this.camera) : _state = camera.state {
    _sub = camera.changes.listen(_apply, onDone: _onEnded);
    unawaited(refresh());
  }

  static final Expando<CameraLive> _all = Expando('CameraLive');

  /// The shared object of [session], made on first use from [camera].
  static CameraLive of(RemoteSession session, CameraSession camera) =>
      _all[session] ??= CameraLive._(camera);

  /// The shared object of [session] if there is one, or else one made from the
  /// camera interface of [client] (the running client's when null). Null where
  /// there is no camera interface.
  static CameraLive? forSession(RemoteSession session, {CameraClient? client}) {
    final existing = _all[session];
    if (existing != null) return existing;
    final access = client ?? currentCameraClient();
    return access == null ? null : of(session, access.sessionCamera(session.sessionId));
  }

  /// The shared object of [session], if one was made.
  static CameraLive? existing(RemoteSession session) => _all[session];

  final CameraSession camera;
  late final StreamSubscription<CameraViewState?> _sub;
  CameraViewState? _state;
  List<CameraDevice>? _devices;
  Object? _listError;
  bool _listing = false;
  bool _requesting = false;
  bool _policyDisabled = false;
  bool _ended = false;
  CameraDevice? _wanted;

  /// Null while the camera is not known to work on this session.
  CameraViewState? get state => _state;

  /// The other side supports the camera and no policy forbids it: the entry of
  /// the toolbar is there.
  bool get available => _state != null && !_policyDisabled && !_ended;

  /// An administrator policy of the other side forbids looking at its camera.
  bool get policyDisabled => _policyDisabled;

  CameraPhase get phase => _state?.phase ?? CameraPhase.idle;

  /// A request is on its way (asked of the core, not answered yet), or waits for
  /// the person at the other computer, or the camera is being opened.
  bool get working =>
      _requesting ||
      phase == CameraPhase.requesting ||
      phase == CameraPhase.awaitingConsent ||
      phase == CameraPhase.starting;

  bool get waitingForConsent => phase == CameraPhase.awaitingConsent;
  bool get viewing => phase == CameraPhase.viewing;

  /// Something was asked for on this session, and nothing has ended it yet: the
  /// tab has more to show than "closed".
  bool get inUse => working || viewing;

  /// Why the latest request or picture ended; null while it did not, or when it
  /// was closed on purpose.
  CameraFailure? get failure => phase == CameraPhase.idle ? _state?.failure : null;

  /// The cameras the other side listed last; null before the first listing.
  List<CameraDevice>? get devices => _devices;

  /// Why the last listing failed; null while it did not.
  Object? get listError => _listError;
  bool get listing => _listing;

  /// The camera asked for or shown right now: the one the core names, looked up
  /// in the listing, else the one that was chosen last.
  CameraDevice? get device {
    final id = _state?.deviceId;
    final wanted = _wanted;
    if (wanted != null && (id == null || id == 0 || wanted.id == id)) return wanted;
    return _find(id) ?? wanted;
  }

  /// The name of the camera [id], when the listing has it.
  String? nameOf(int id) => _find(id)?.name;

  CameraDevice? _find(int? id) {
    if (id == null) return null;
    for (final d in _devices ?? const <CameraDevice>[]) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// Picture size and texture, once the first frame has arrived.
  int? get textureId => _state?.textureId;
  int? get width => _state?.width;
  int? get height => _state?.height;

  /// Asks the core for the current state; the capability may have appeared.
  Future<void> refresh() async {
    try {
      _apply(await camera.refresh());
    } on Object {
      // Nothing to show if the core cannot say; the state stays as it was.
    }
  }

  /// Lists the other side's cameras. A policy that forbids them takes the
  /// toolbar entry away.
  Future<void> loadDevices() async {
    if (_listing) return;
    _listing = true;
    _listError = null;
    // Told after the caller's frame: the first call often comes from initState.
    scheduleMicrotask(_notify);
    try {
      _devices = await camera.listCameras();
    } on Object catch (error) {
      _listError = error;
      if (_isPolicy(error)) _policyDisabled = true;
    } finally {
      _listing = false;
      _notify();
    }
  }

  /// Asks to see [device]. Throws the bridge's error when the request cannot
  /// even be made; how it goes is told through [state].
  Future<void> open(CameraDevice device) => _ask(device, camera.open);

  /// Closes the camera that is on and asks for [device].
  Future<void> switchTo(CameraDevice device) => _ask(device, camera.switchCamera);

  Future<void> _ask(CameraDevice device, Future<void> Function(int) action) async {
    _wanted = device;
    _requesting = true;
    _notify();
    try {
      await action(device.id);
    } on Object catch (error) {
      if (_isPolicy(error)) _policyDisabled = true;
      rethrow;
    } finally {
      _requesting = false;
      _notify();
    }
  }

  /// Cancels a request that waits, or closes the camera.
  Future<void> close() async {
    try {
      await camera.close();
    } finally {
      _notify();
    }
  }

  void _apply(CameraViewState? next) {
    final before = _state;
    _state = next;
    if (next?.failure == CameraFailure.policyDisabled) _policyDisabled = true;
    if (before?.phase == next?.phase &&
        before?.failure == next?.failure &&
        before?.id == next?.id &&
        before?.deviceId == next?.deviceId &&
        before?.textureId == next?.textureId &&
        before?.width == next?.width &&
        before?.height == next?.height) {
      return;
    }
    _notify();
  }

  void _onEnded() {
    _ended = true;
    _state = null;
    _notify();
  }

  static bool _isPolicy(Object error) =>
      error is KdError && error.code == CameraFailure.policyDisabled.code;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
