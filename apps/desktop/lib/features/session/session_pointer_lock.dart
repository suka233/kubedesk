import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'input_rules.dart';

extension RemoteSessionPointerLock on RemoteSession {
  /// Whether this session and the controller platform support locking now.
  bool get canLockPointer => SessionPointerLock.of(this).canLock;

  /// Whether the native window has acquired the pointer.
  ValueListenable<bool> get pointerLocked => SessionPointerLock.of(this).locked;

  /// Locks the pointer to the active session picture, if it can receive input.
  Future<void> lockPointer() => SessionPointerLock.of(this).lock();

  /// Releases the pointer if it belongs to this session.
  Future<void> unlockPointer() => SessionPointerLock.of(this).unlock();

  /// The controller's shortcut, or an empty string on unsupported platforms.
  String get pointerLockShortcutLabel => switch (defaultTargetPlatform) {
    TargetPlatform.windows => 'Ctrl+Alt+Shift+Z',
    TargetPlatform.macOS => '⌃⌥⇧Z',
    _ => '',
  };
}

typedef PointerLockGeometry = ({int viewId, Rect bounds});

/// The visible picture of one view of a session.
class PointerLockSurface {
  const PointerLockSurface({required this.geometry, required this.prepare});

  final PointerLockGeometry? Function() geometry;
  final VoidCallback prepare;
}

/// Tracks the native capture for a session that may have more than one view.
class SessionPointerLock {
  SessionPointerLock._(this._session);

  static final _sessions = Expando<SessionPointerLock>();
  static final _requests = <int, SessionPointerLock>{};
  static int _nextRequest = 0;
  static final _channel = const MethodChannel('kubedesk/pointer-lock')
    ..setMethodCallHandler(_nativeEvent);

  static SessionPointerLock of(RemoteSession session) =>
      _sessions[session] ??= SessionPointerLock._(session);

  final RemoteSession _session;
  final _locked = ValueNotifier(false);
  PointerLockSurface? _surface;
  PointerLockGeometry? _geometry;
  int? _request;

  ValueListenable<bool> get locked => _locked;

  bool get canLock {
    final game = _session.gameMode.value;
    return game.enabled &&
        game.relativeMouseSupported &&
        supportsPointerLock(defaultTargetPlatform);
  }

  /// Includes acquisition so a legacy hover cannot send an absolute position
  /// while the native lock reply is on its way back.
  bool captures(PointerLockSurface surface) => _surface == surface && _request != null;

  void show(PointerLockSurface surface) {
    if (_surface == surface) return;
    unawaited(unlock());
    _surface = surface;
  }

  void hide(PointerLockSurface surface) {
    if (_surface != surface) return;
    _surface = null;
    unawaited(unlock());
  }

  Future<void> lock() async {
    if (!canLock || _request != null) return;
    final surface = _surface;
    final geometry = surface?.geometry();
    final handle = _session.gameModeInputHandle;
    if (surface == null || geometry == null || handle == null || handle == 0) return;

    final request = ++_nextRequest;
    _request = request;
    _geometry = geometry;
    _requests[request] = this;
    _session.gameMode.addListener(_checkGameMode);
    surface.prepare();
    final acquired = await _call('lock', request, geometry: geometry, handle: handle);
    if (request != _request) return;
    if (acquired) {
      _locked.value = true;
    } else {
      _finish(request);
    }
  }

  Future<void> unlock() async {
    final request = _request;
    if (request == null) return;
    final released = _call('unlock', request);
    _finish(request);
    await released;
  }

  void refresh(PointerLockSurface surface) {
    final request = _request;
    if (request == null || _surface != surface) return;
    final geometry = surface.geometry();
    if (geometry == null || geometry.viewId != _geometry?.viewId) {
      unawaited(unlock());
    } else if (geometry != _geometry) {
      _geometry = geometry;
      unawaited(_updateBounds(request, geometry));
    }
  }

  Future<void> _updateBounds(int request, PointerLockGeometry geometry) async {
    final updated = await _call('update', request, geometry: geometry);
    if (!updated && _request == request) await unlock();
  }

  void _checkGameMode() {
    if (!canLock) unawaited(unlock());
  }

  void _finish(int request) {
    _requests.remove(request);
    _session.gameMode.removeListener(_checkGameMode);
    _request = null;
    _geometry = null;
    _locked.value = false;
  }

  static Future<void> _nativeEvent(MethodCall call) async {
    if (call.method == 'unlocked' && call.arguments is int) {
      final request = call.arguments as int;
      _requests[request]?._finish(request);
    }
  }

  static Future<bool> _call(
    String method,
    int request, {
    PointerLockGeometry? geometry,
    int? handle,
  }) async {
    try {
      return await _channel.invokeMethod<bool>(method, {
            'requestId': request,
            'inputHandle': ?handle,
            if (geometry != null) ...{
              'viewId': geometry.viewId,
              'left': geometry.bounds.left,
              'top': geometry.bounds.top,
              'right': geometry.bounds.right,
              'bottom': geometry.bounds.bottom,
            },
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
