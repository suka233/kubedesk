import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'errors.dart';
import 'session.dart';

/// The negotiated game-mode capabilities and requested quality for a session.
@immutable
class GameModeStatus {
  const GameModeStatus({
    this.supported = false,
    this.suggested = false,
    this.enabled = false,
    this.targetFps = 0,
    this.maxBitrateKbps = 0,
    this.relativeMouseSupported = false,
  });

  final bool supported;
  final bool suggested;
  final bool enabled;
  final int targetFps;
  final int maxBitrateKbps;
  final bool relativeMouseSupported;
}

/// Optional game-mode support implemented by remote desktop sessions.
abstract interface class SessionGameModeAccess {
  ValueListenable<GameModeStatus> get gameModeState;
  Future<void> updateGameMode(bool enabled, int fps);
  int? get nativeInputHandle;
}

extension RemoteSessionGameMode on RemoteSession {
  static final ValueListenable<GameModeStatus> _unsupported = ValueNotifier(const GameModeStatus());

  /// The latest state and changes for this connection.
  ValueListenable<GameModeStatus> get gameMode => switch (this) {
    final SessionGameModeAccess access => access.gameModeState,
    _ => _unsupported,
  };

  /// Opaque token for native relative input; re-read after reconnecting.
  int? get gameModeInputHandle => switch (this) {
    final SessionGameModeAccess access => access.nativeInputHandle,
    _ => null,
  };

  /// Enables game mode using this window's refresh rate. Pass its [view] in a multi-view app.
  Future<void> setGameMode(bool enabled, {ui.FlutterView? view}) async {
    if (this case final SessionGameModeAccess access) {
      final target = enabled ? _targetFps(view) : 60;
      await access.updateGameMode(enabled, target);
      return;
    }
    throw const KdError('game_mode_unsupported', 'Game mode is unavailable');
  }
}

int _targetFps(ui.FlutterView? view) {
  final views = ui.PlatformDispatcher.instance.views;
  final window = view ?? (views.length == 1 ? views.single : null);
  if (window == null || window.platformDispatcher.displays.isEmpty) return 60;
  final hz = window.display.refreshRate;
  return hz.isFinite && hz > 0 ? hz.clamp(30, 120).round() : 60;
}
