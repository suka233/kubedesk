import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../windowing/window_controls.dart';
import 'session_game_mode.dart';
import 'session_notice.dart';
import 'session_pointer_lock.dart';
import 'session_status.dart';
import 'session_view_state.dart';

/// Small translucent window with the frame rate, round-trip time and bitrate,
/// for a corner of the picture while game mode is on. It takes no pointer
/// events, so it stays out of the way of a game, also while the mouse is locked.
class GamePerformanceHud extends StatelessWidget {
  const GamePerformanceHud({super.key, required this.stats});

  final ValueListenable<SessionStats> stats;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return IgnorePointer(
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: stats,
          builder: (context, _) {
            final s = stats.value;
            final l = context.l10n;
            final fps = s.fps.round();
            final mbps = megabitsFixedText(s.bitrateKbps);
            final style = Theme.of(context).textTheme.labelMedium!.copyWith(
              color: t.textPrimary,
              fontWeight: FontWeight.w600,
              fontFeatures: KdTheme.tabularFigures,
            );
            Widget divider() => Container(
              width: 1,
              height: 12,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: t.outlineStrong.withValues(alpha: 0.7),
            );
            return Semantics(
              container: true,
              label: l.gameModeHudSpoken(fps, s.rttMs, mbps),
              excludeSemantics: true,
              child: Container(
                key: const ValueKey('game-mode-hud-window'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: t.surfaceRaised.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: t.outline.withValues(alpha: 0.9)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    KdStatusDot(tone: qualityTone(s), size: 6),
                    const SizedBox(width: 8),
                    Text(l.gameModeHudFps(fps), style: style),
                    divider(),
                    Text(l.gameModeHudMs(s.rttMs), style: style),
                    divider(),
                    Text(l.gameModeHudMbps(mbps), style: style),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A small notice at the top of the picture: it says that the mouse is locked
/// and how to release it, and goes after a moment. A release that happens
/// while the window is in front is told as lightly. It takes no pointer events.
class PointerLockNotice extends StatefulWidget {
  const PointerLockNotice({
    super.key,
    required this.locked,
    required this.shortcut,
    this.focused,
    this.lockedFor = const Duration(milliseconds: 2800),
    this.unlockedFor = const Duration(milliseconds: 1600),
  });

  final ValueListenable<bool> locked;

  /// The shortcut that releases the mouse, as the user reads it; empty where
  /// the platform has none.
  final String shortcut;

  /// Whether the window is in front. A release in a window that is not has
  /// nobody to tell.
  final ValueListenable<bool>? focused;

  final Duration lockedFor;
  final Duration unlockedFor;

  @override
  State<PointerLockNotice> createState() => _PointerLockNoticeState();
}

class _PointerLockNoticeState extends State<PointerLockNotice> {
  Timer? _timer;
  bool _visible = false;

  /// What the notice says, kept while it fades out.
  bool _says = true;
  late bool _wasLocked = widget.locked.value;

  @override
  void initState() {
    super.initState();
    widget.locked.addListener(_changed);
    if (_wasLocked) _show(locked: true);
  }

  @override
  void didUpdateWidget(PointerLockNotice old) {
    super.didUpdateWidget(old);
    if (old.locked != widget.locked) {
      old.locked.removeListener(_changed);
      widget.locked.addListener(_changed);
      _wasLocked = widget.locked.value;
    }
  }

  @override
  void dispose() {
    widget.locked.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  void _changed() {
    final now = widget.locked.value;
    if (now == _wasLocked) return;
    _wasLocked = now;
    if (now) {
      setState(() => _show(locked: true));
    } else if (widget.focused?.value ?? true) {
      setState(() => _show(locked: false));
    } else {
      _timer?.cancel();
      setState(() => _visible = false);
    }
  }

  void _show({required bool locked}) {
    _says = locked;
    _visible = true;
    _timer?.cancel();
    _timer = Timer(locked ? widget.lockedFor : widget.unlockedFor, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = _says
        ? (widget.shortcut.isEmpty ? l.gameModeLockedPlain : l.gameModeLocked(widget.shortcut))
        : l.gameModeUnlocked;
    return IgnorePointer(
      child: ExcludeSemantics(
        excluding: !_visible,
        child: AnimatedSlide(
          duration: _visible ? KdTokens.medium : KdTokens.slow,
          curve: KdTokens.curve,
          offset: _visible ? Offset.zero : const Offset(0, -0.3),
          child: AnimatedOpacity(
            key: const ValueKey('pointer-lock-notice-fade'),
            duration: _visible ? KdTokens.medium : const Duration(milliseconds: 500),
            curve: Curves.easeOut,
            opacity: _visible ? 1 : 0,
            child: Semantics(
              liveRegion: true,
              label: text,
              excludeSemantics: true,
              child: Container(
                key: const ValueKey('pointer-lock-notice'),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: t.surfaceRaised.withValues(alpha: 0.96),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: t.outline),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _says ? Icons.gps_fixed_rounded : Icons.mouse_outlined,
                      size: 16,
                      color: _says ? t.accent : t.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(child: Text(text, style: Theme.of(context).textTheme.labelLarge)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The light suggestion to turn game mode on when the connection is direct and
/// fast. It shows once per connection, never takes the keyboard from the
/// picture, and goes by itself after a few seconds (not while the pointer is on
/// it). Nothing is drawn while there is nothing to suggest.
class GameModeSuggestion extends StatefulWidget {
  const GameModeSuggestion({
    super.key,
    required this.session,
    required this.view,
    required this.active,
    this.onDone,
    this.shownFor = const Duration(seconds: 9),
  });

  final RemoteSession session;
  final SessionViewState view;

  /// The page may put the suggestion up now: the session is connected and this
  /// is the tab in front.
  final bool active;

  /// Called after a button was used, to give the keyboard back to the picture.
  final VoidCallback? onDone;

  /// How long it stays when nothing is done with it.
  final Duration shownFor;

  @override
  State<GameModeSuggestion> createState() => _GameModeSuggestionState();
}

class _GameModeSuggestionState extends State<GameModeSuggestion> {
  Timer? _timer;
  bool _shown = false;

  /// What this state listens to, so that it lets go of the same one.
  late ValueListenable<GameModeStatus> _game;

  @override
  void initState() {
    super.initState();
    _game = sessionGameMode(widget.session)..addListener(_changed);
    _evaluate();
  }

  @override
  void didUpdateWidget(GameModeSuggestion old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _game.removeListener(_changed);
      _game = sessionGameMode(widget.session)..addListener(_changed);
      _timer?.cancel();
      _shown = false;
    }
    _evaluate();
  }

  @override
  void dispose() {
    _game.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(_evaluate);
  }

  /// Puts the suggestion up the one time it is due, and takes it down when it
  /// has no point any more (game mode came on, or the other side lost it).
  void _evaluate() {
    final game = _game.value;
    if (_shown) {
      if (game.enabled || !game.supported) {
        _hide();
      } else if (!widget.active) {
        // Nobody saw it go: it is put up again when the tab is back.
        _hide();
        widget.view.gameSuggestionDone = false;
      }
      return;
    }
    if (!widget.active ||
        widget.view.gameSuggestionDone ||
        !game.supported ||
        !game.suggested ||
        game.enabled) {
      return;
    }
    widget.view.gameSuggestionDone = true;
    _shown = true;
    _arm(widget.shownFor);
  }

  void _arm(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, () {
      if (mounted) setState(_hide);
    });
  }

  void _hide() {
    _timer?.cancel();
    _shown = false;
  }

  Future<void> _turnOn() async {
    setState(_hide);
    widget.onDone?.call();
    await switchGameMode(context, widget.session, true);
  }

  void _dismiss() {
    setState(_hide);
    widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: KdTokens.medium,
    switchInCurve: KdTokens.curve,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.25), end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: _shown
        ? MouseRegion(
            key: const ValueKey('game-mode-suggestion'),
            // Not taken away from somebody who is reading it.
            onEnter: (_) => _timer?.cancel(),
            onExit: (_) {
              if (_shown) _arm(const Duration(seconds: 3));
            },
            child: _SuggestionCard(onTurnOn: () => unawaited(_turnOn()), onDismiss: _dismiss),
          )
        : const SizedBox.shrink(key: ValueKey('no-game-mode-suggestion')),
  );
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({required this.onTurnOn, required this.onDismiss});

  final VoidCallback onTurnOn;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    const compact = Size(0, KdTokens.compactControlHeight);
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.gameModeSuggestBody,
      child: SessionNoticeCard(
        tone: KdTone.accent,
        maxWidth: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Icon(Icons.sports_esports_rounded, size: 18, color: t.accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      l.gameModeSuggestBody,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('game-mode-suggestion-dismiss'),
                  style: TextButton.styleFrom(
                    minimumSize: compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    foregroundColor: t.textSecondary,
                  ),
                  onPressed: onDismiss,
                  child: Text(l.gameModeSuggestDismiss),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  key: const ValueKey('game-mode-suggestion-on'),
                  style: FilledButton.styleFrom(
                    minimumSize: compact,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  onPressed: onTurnOn,
                  child: Text(l.gameModeSuggestTurnOn),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Draws nothing. After game mode comes on it tells, once per session, how to
/// lock the mouse, in a toast, so the window that has the user's attention says
/// it and the others do not.
class GameModeLockTip extends StatefulWidget {
  const GameModeLockTip({super.key, required this.session, required this.view, this.focused});

  final RemoteSession session;
  final SessionViewState view;

  /// Whether the window is in front; the tip waits for the one that is.
  final ValueListenable<bool>? focused;

  @override
  State<GameModeLockTip> createState() => _GameModeLockTipState();
}

class _GameModeLockTipState extends State<GameModeLockTip> {
  late bool _wasOn;

  /// What this state listens to, so that it lets go of the same one.
  late ValueListenable<GameModeStatus> _game;

  @override
  void initState() {
    super.initState();
    _game = sessionGameMode(widget.session)..addListener(_changed);
    _wasOn = _game.value.enabled;
  }

  @override
  void didUpdateWidget(GameModeLockTip old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _game.removeListener(_changed);
      _game = sessionGameMode(widget.session)..addListener(_changed);
      _wasOn = _game.value.enabled;
    }
  }

  @override
  void dispose() {
    _game.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final on = _game.value.enabled;
    final turnedOn = on && !_wasOn;
    _wasOn = on;
    if (!turnedOn || widget.view.gameLockTipShown) return;
    final shortcut = widget.session.pointerLockShortcutLabel;
    if (!widget.session.canLockPointer || shortcut.isEmpty) return;
    final inFront = widget.focused?.value ?? true;
    final tabShown = context.getInheritedWidgetOfExactType<TabScope>()?.active ?? true;
    if (!inFront || !tabShown) return;
    widget.view.gameLockTipShown = true;
    showKdToast(context, context.l10n.gameModeLockTip(shortcut));
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
