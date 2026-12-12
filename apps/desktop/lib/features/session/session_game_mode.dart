import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_pointer_lock.dart';

final _noGameMode = ValueNotifier(const GameModeStatus());

/// The game mode state of [session] for a widget to listen to. A session that
/// has closed lets its notifier go, and a widget that is built once more for
/// the closed state must not listen to it: it gets one that never changes.
ValueListenable<GameModeStatus> sessionGameMode(RemoteSession session) =>
    session.currentState.isClosed ? _noGameMode : session.gameMode;

/// A bitrate in megabits per second as the user reads it: whole numbers
/// without a decimal (`50`), others with one (`12.5`).
String megabitsText(int kbps) {
  final mbps = kbps / 1000;
  return mbps == mbps.roundToDouble() ? '${mbps.round()}' : mbps.toStringAsFixed(1);
}

/// A bitrate for the performance overlay: always one decimal, so the figure
/// keeps its width while it changes.
String megabitsFixedText(int kbps) => (kbps / 1000).toStringAsFixed(1);

/// What game mode asks the other computer for, as "Up to 120 fps · 50 Mbps".
String gameModeTargetText(AppLocalizations l, GameModeStatus game) =>
    l.gameModeTarget(game.targetFps, megabitsText(game.maxBitrateKbps));

/// The sentence for a game mode switch that did not work, in plain words.
String gameModeErrorText(AppLocalizations l, Object error, {required bool enabling}) {
  if (error is KdError && error.code == 'game_mode_unsupported') {
    return l.gameModeErrorUnsupported;
  }
  return enabling ? l.gameModeEnableFailed : l.gameModeDisableFailed;
}

/// Turns game mode on or off for [session], using the refresh rate of the
/// screen the window is on, and tells what went wrong in a toast on [context]
/// (a context that stays while a menu goes away). True when it worked.
Future<bool> switchGameMode(BuildContext context, RemoteSession session, bool enabled) async {
  final l = context.l10n;
  final view = View.maybeOf(context);
  try {
    await session.setGameMode(enabled, view: view);
    return true;
  } on Object catch (error) {
    if (context.mounted) {
      showKdToast(context, gameModeErrorText(l, error, enabling: enabled), tone: KdTone.danger);
    }
    return false;
  }
}

/// Locks the pointer to the picture of [session] and says so in a toast on
/// [context] when it did not work (no picture to lock to, no input allowed).
Future<void> lockPointerWithFeedback(BuildContext context, RemoteSession session) async {
  final l = context.l10n;
  await session.lockPointer();
  if (!session.pointerLocked.value && context.mounted) {
    showKdToast(context, l.gameModeLockMouseFailed, tone: KdTone.danger);
  }
}
