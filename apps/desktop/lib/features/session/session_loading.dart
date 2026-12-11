import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import 'brand_bricks.dart';

/// Where a session is on its way to a picture.
enum SessionLoadStage {
  /// Finding the other computer and opening a route to it.
  connecting,

  /// Setting up the encrypted link and checking who is who.
  authenticating,

  /// The other side is asked to accept.
  approval,

  /// Everything is in place; the first picture is on its way.
  picture,

  /// The link of a running session dropped and is being restored. There are no
  /// steps to show: it is not known how far the way back is.
  link,
}

/// What the loading screen says right now.
@immutable
class SessionLoadProgress {
  const SessionLoadProgress({
    required this.stage,
    this.reconnecting = false,
    this.approvalSeen = false,
    this.attempt,
    this.failed = false,
  });

  final SessionLoadStage stage;

  /// The session was up before and is being restored.
  final bool reconnecting;

  /// The other side was asked to accept, so the steps include that.
  final bool approvalSeen;

  /// Reconnect attempt number of a dropped link, when known.
  final int? attempt;

  /// The step [stage] did not get done; the steps show where it stopped.
  final bool failed;

  /// What to show for a session in [state], or null for nothing: it has a
  /// picture, or it is over.
  static SessionLoadProgress? of(
    SessionState state, {
    required bool hasPicture,
    bool reconnecting = false,
    bool approvalSeen = false,
  }) {
    SessionLoadProgress at(SessionLoadStage stage) => SessionLoadProgress(
      stage: stage,
      reconnecting: reconnecting,
      approvalSeen: approvalSeen,
    );
    return switch (state.kind) {
      SessionStateKind.connecting => at(SessionLoadStage.connecting),
      SessionStateKind.authenticating => at(SessionLoadStage.authenticating),
      SessionStateKind.waitingApproval => at(SessionLoadStage.approval),
      SessionStateKind.connected => hasPicture ? null : at(SessionLoadStage.picture),
      SessionStateKind.closed => null,
    };
  }

  /// How long one stage may take before the screen says why it might, and what
  /// can be done.
  static Duration slowAfter(SessionLoadStage stage) => switch (stage) {
    SessionLoadStage.connecting => const Duration(seconds: 8),
    SessionLoadStage.authenticating => const Duration(seconds: 8),
    SessionLoadStage.approval => const Duration(seconds: 20),
    SessionLoadStage.picture => const Duration(seconds: 6),
    SessionLoadStage.link => const Duration(seconds: 10),
  };

  @override
  bool operator ==(Object other) =>
      other is SessionLoadProgress &&
      other.stage == stage &&
      other.reconnecting == reconnecting &&
      other.approvalSeen == approvalSeen &&
      other.attempt == attempt &&
      other.failed == failed;

  @override
  int get hashCode => Object.hash(stage, reconnecting, approvalSeen, attempt, failed);
}

/// What the page lets the loading screen do and know besides the stage.
@immutable
class SessionLoadOptions {
  const SessionLoadOptions({
    this.key,
    this.reconnecting = false,
    this.approvalSeen = false,
    this.onCancel,
  });

  final Key? key;
  final bool reconnecting;
  final bool approvalSeen;

  /// Gives up on the connection; null hides the button.
  final VoidCallback? onCancel;
}

/// Puts the loading screen over the picture while there is [progress], and
/// takes it away softly once there is none: the picture beneath is already
/// there, so it never waits for the screen to be gone. While it fades it does
/// not take the pointer.
class SessionLoadingLayer extends StatefulWidget {
  const SessionLoadingLayer({
    super.key,
    required this.progress,
    required this.peerName,
    this.onCancel,
    this.actions,
    this.notice,
    this.verification,
    this.card,
  });

  final SessionLoadProgress? progress;
  final String peerName;
  final VoidCallback? onCancel;
  final Widget? actions;

  /// Something to know about this attempt, under the sentence of the step.
  final Widget? notice;

  /// Something to check with the other side while waiting, under the steps.
  final Widget? verification;

  /// A step that needs the user (a password, a decision, the reason a step
  /// failed). It takes the place of the sentence and of what waits below the
  /// steps, so the bricks and the steps stay where they were.
  final Widget? card;

  @override
  State<SessionLoadingLayer> createState() => _SessionLoadingLayerState();
}

class _SessionLoadingLayerState extends State<SessionLoadingLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade;
  SessionLoadProgress? _shown;

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(vsync: this, duration: KdTokens.medium)
      ..addStatusListener(_onStatus);
    final progress = widget.progress;
    if (progress == null) return;
    _shown = progress;
    // A screen over a picture fades in; one over nothing is just there.
    if (progress.reconnecting) {
      _fade.forward();
    } else {
      _fade.value = 1;
    }
  }

  @override
  void didUpdateWidget(SessionLoadingLayer old) {
    super.didUpdateWidget(old);
    final progress = widget.progress;
    if (progress != null) {
      _shown = progress;
      if (!_fade.isForwardOrCompleted) _fade.forward();
    } else if (_shown != null && _fade.isForwardOrCompleted) {
      _fade.reverse();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && widget.progress == null && _shown != null) {
      setState(() => _shown = null);
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    if (shown == null) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: widget.progress == null,
      child: AnimatedBuilder(
        animation: _fade,
        builder: (context, child) => Opacity(
          opacity: Curves.easeOut.transform(_fade.value),
          child: Transform.scale(scale: 1 + 0.02 * (1 - _fade.value), child: child),
        ),
        child: SessionLoadingView(
          key: const ValueKey('session-loading'),
          progress: shown,
          peerName: widget.peerName,
          onCancel: widget.onCancel,
          actions: widget.actions,
          notice: widget.notice,
          verification: widget.verification,
          card: widget.card,
        ),
      ),
    );
  }
}

/// The screen over a session that has no picture yet: the brand bricks, what
/// is going on in a sentence, the steps, and when a step takes long, what might
/// be the reason and what can be done.
class SessionLoadingView extends StatefulWidget {
  const SessionLoadingView({
    super.key,
    required this.progress,
    required this.peerName,
    this.onCancel,
    this.actions,
    this.notice,
    this.verification,
    this.card,
  });

  final SessionLoadProgress progress;
  final String peerName;
  final VoidCallback? onCancel;
  final Widget? actions;
  final Widget? notice;
  final Widget? verification;
  final Widget? card;

  @override
  State<SessionLoadingView> createState() => _SessionLoadingViewState();
}

class _SessionLoadingViewState extends State<SessionLoadingView> {
  /// From this height of the screen on, the bricks keep a good size while there is
  /// something to read next to them.
  static const double _roomyHeight = 640;

  late DateTime _since = SecondClock.currentTime();

  @override
  void didUpdateWidget(SessionLoadingView old) {
    super.didUpdateWidget(old);
    // Every step has its own patience.
    if (old.progress.stage != widget.progress.stage ||
        old.progress.reconnecting != widget.progress.reconnecting ||
        (old.card != null && widget.card == null)) {
      _since = SecondClock.currentTime();
    }
  }

  BrickGlyph get _glyph => switch (widget.progress.stage) {
    SessionLoadStage.connecting || SessionLoadStage.link => BrickGlyph.server,
    SessionLoadStage.authenticating => BrickGlyph.lock,
    SessionLoadStage.approval => BrickGlyph.laptop,
    SessionLoadStage.picture => BrickGlyph.monitor,
  };

  String _message(AppLocalizations l) {
    final peer = widget.peerName;
    final p = widget.progress;
    return switch (p.stage) {
      SessionLoadStage.connecting =>
        p.reconnecting ? l.sessionLoadServerAgain(peer) : l.sessionLoadServer(peer),
      SessionLoadStage.authenticating =>
        p.reconnecting ? l.sessionLoadSecureAgain(peer) : l.sessionLoadSecure(peer),
      SessionLoadStage.approval =>
        p.reconnecting ? l.sessionLoadApprovalAgain(peer) : l.sessionLoadApproval(peer),
      SessionLoadStage.picture => p.reconnecting ? l.sessionLoadPictureAgain : l.sessionLoadPicture,
      SessionLoadStage.link =>
        p.attempt == null
            ? l.sessionLinkReconnecting
            : l.sessionLinkReconnectingAttempt(p.attempt!),
    };
  }

  /// Why this step may be slow and what to do, once it has taken a while.
  String _slowHint(AppLocalizations l) {
    final peer = widget.peerName;
    final p = widget.progress;
    if (p.reconnecting && p.stage != SessionLoadStage.picture || p.stage == SessionLoadStage.link) {
      return l.sessionLoadSlowAgain(peer);
    }
    return switch (p.stage) {
      SessionLoadStage.connecting => l.sessionLoadSlowServer(peer),
      SessionLoadStage.authenticating => l.sessionLoadSlowSecure,
      SessionLoadStage.approval => l.sessionLoadSlowApproval(peer),
      SessionLoadStage.picture || SessionLoadStage.link => l.sessionLoadSlowPicture,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final p = widget.progress;
    final asking = widget.card != null;
    // With something to read or decide, the bricks make room for it.
    final compact = asking || widget.verification != null;
    final title = p.reconnecting
        ? l.sessionLoadTitleAgain(widget.peerName)
        : l.sessionLoadTitle(widget.peerName);
    return Stack(
      fit: StackFit.expand,
      children: [
        // Over a picture that is being restored, the picture still shows through.
        IgnorePointer(child: _Backdrop(translucent: p.reconnecting)),
        LayoutBuilder(
          builder: (context, box) {
            final cell = box.maxHeight >= 700 ? 16.0 : (box.maxHeight >= 500 ? 12.0 : 8.0);
            final width = (box.maxWidth - 2 * KdTokens.s24).clamp(0.0, 520.0);
            return Center(
              // A window too small for all of it shows all of it, smaller.
              child: Padding(
                padding: const EdgeInsets.all(KdTokens.s24),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: width,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _Mark(
                          glyph: _glyph,
                          cell: cell,
                          // Smaller still where the window has little height.
                          compactCell: box.maxHeight >= _roomyHeight ? 8 : 4,
                          compact: compact,
                        ),
                        _Collapse(
                          child: asking
                              ? null
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IgnorePointer(
                                      child: Text(
                                        title,
                                        style: text.titleLarge!.copyWith(
                                          color: t.textPrimary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(height: KdTokens.s8),
                                    AnimatedSize(
                                      duration: KdTokens.medium,
                                      curve: KdTokens.curve,
                                      alignment: Alignment.topCenter,
                                      child: AnimatedSwitcher(
                                        duration: KdTokens.slow,
                                        switchInCurve: KdTokens.curve,
                                        layoutBuilder: (current, previous) => Stack(
                                          alignment: Alignment.topCenter,
                                          children: [...previous, ?current],
                                        ),
                                        child: Semantics(
                                          key: ValueKey((p.stage, p.reconnecting, p.attempt)),
                                          liveRegion: true,
                                          child: IgnorePointer(
                                            child: Text(
                                              _message(l),
                                              style: text.bodyLarge!.copyWith(
                                                color: t.textSecondary,
                                                height: 1.45,
                                              ),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (widget.notice case final notice?) ...[
                                      const SizedBox(height: KdTokens.s16),
                                      notice,
                                    ],
                                  ],
                                ),
                        ),
                        if (p.stage == SessionLoadStage.link) ...[
                          const SizedBox(height: KdTokens.s4),
                          IgnorePointer(
                            child: Text(
                              l.sessionLinkWillResume,
                              style: text.bodyMedium!.copyWith(color: t.textTertiary),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ] else ...[
                          AnimatedPadding(
                            duration: KdTokens.slow,
                            curve: KdTokens.curve,
                            padding: EdgeInsets.only(top: compact ? KdTokens.s16 : KdTokens.s32),
                            child: IgnorePointer(child: _Steps(progress: p)),
                          ),
                        ],
                        _Collapse(
                          child: widget.verification == null || asking
                              ? null
                              : Padding(
                                  padding: const EdgeInsets.only(top: KdTokens.s20),
                                  child: widget.verification,
                                ),
                        ),
                        AnimatedSize(
                          duration: KdTokens.medium,
                          curve: KdTokens.curve,
                          alignment: Alignment.topCenter,
                          // A card has a shadow, which reaches past its size.
                          clipBehavior: Clip.none,
                          child: AnimatedSwitcher(
                            duration: KdTokens.medium,
                            reverseDuration: KdTokens.fast,
                            switchInCurve: KdTokens.curve,
                            // What leaves does so on top of what comes, so the
                            // room it took is given up at once.
                            layoutBuilder: (current, previous) => Stack(
                              alignment: Alignment.topCenter,
                              clipBehavior: Clip.none,
                              children: [
                                for (final gone in previous)
                                  Positioned(top: 0, left: 0, right: 0, child: gone),
                                ?current,
                              ],
                            ),
                            child: widget.card != null
                                ? Padding(
                                    key: widget.card!.key ?? const ValueKey('session-loading-card'),
                                    padding: const EdgeInsets.only(top: KdTokens.s16),
                                    child: widget.card,
                                  )
                                : _tail(l),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /// What waits under the steps while nothing is asked: the buttons, and after a
  /// while why it may take long.
  Widget _tail(AppLocalizations l) {
    final p = widget.progress;
    return Column(
      key: const ValueKey('session-loading-tail'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.actions case final actions?) ...[
          const SizedBox(height: KdTokens.s16),
          actions,
        ],
        // The room for it is given by the AnimatedSize around what is under the steps.
        SecondTicker(
          builder: (context, now) {
            final waited = now.difference(_since);
            final slow = waited >= SessionLoadProgress.slowAfter(p.stage);
            return slow
                ? Padding(
                    padding: const EdgeInsets.only(top: KdTokens.s24),
                    child: _SlowHint(
                      key: const ValueKey('session-loading-slow'),
                      message: _slowHint(l),
                      elapsed: l.sessionLoadElapsed(waited.inSeconds),
                      onCancel: widget.onCancel,
                    ),
                  )
                : const SizedBox(width: double.infinity);
          },
        ),
      ],
    );
  }
}

/// The brand bricks, at full size while the screen only waits and smaller while
/// it has something to say. The bricks are not rebuilt for that: they keep
/// moving and are only drawn smaller.
class _Mark extends StatelessWidget {
  const _Mark({
    required this.glyph,
    required this.cell,
    required this.compactCell,
    required this.compact,
  });

  final BrickGlyph glyph;
  final double cell;

  /// Side of a brick while [compact]. Like [cell] a multiple of four, so that no
  /// brick leaves a seam.
  final double compactCell;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scale = compact ? math.min(1.0, compactCell / cell) : 1.0;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: scale),
      duration: KdTokens.slow,
      curve: KdTokens.curve,
      child: BrickLoader(glyph: glyph, cell: cell),
      builder: (context, s, child) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: cell * 14 * s,
            child: FittedBox(child: child),
          ),
          SizedBox(height: cell * 2.4 * s),
        ],
      ),
    );
  }
}

/// Opens to the height of [child] while fading it in, and closes again while
/// fading the child it had out. A null [child] is closed.
class _Collapse extends StatefulWidget {
  const _Collapse({required this.child});

  final Widget? child;

  @override
  State<_Collapse> createState() => _CollapseState();
}

class _CollapseState extends State<_Collapse> {
  Widget? _last;

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    if (child != null) _last = child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: child == null ? 0 : 1),
      duration: KdTokens.slow,
      curve: KdTokens.curve,
      builder: (context, openness, _) {
        if (openness == 0 || _last == null) {
          // What it had to show is no longer needed once it is closed.
          if (child == null) _last = null;
          return const SizedBox(width: double.infinity);
        }
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: openness,
            child: Opacity(opacity: openness, child: _last),
          ),
        );
      },
    );
  }
}

/// The ground of the loading screen: the colours of the icon, faint, on the
/// quiet colour of the window.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.translucent});

  final bool translucent;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final dark = t.isDark;
    final alpha = translucent ? 0.9 : 1.0;
    final top = (dark ? t.canvas : t.surface).withValues(alpha: alpha);
    final bottom = (dark ? t.videoBackdrop : t.canvas).withValues(alpha: alpha);
    final strength = dark ? 0.1 : 0.09;
    const teal = Color(0xFF35E8C4);
    const violet = Color(0xFF9A7DFF);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, bottom],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.85, -1),
                radius: 1.1,
                colors: [
                  teal.withValues(alpha: strength),
                  teal.withValues(alpha: 0),
                ],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.9, 1),
                radius: 1.1,
                colors: [
                  violet.withValues(alpha: strength),
                  violet.withValues(alpha: 0),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The steps on the way to the picture, with the one that is going on marked.
class _Steps extends StatelessWidget {
  const _Steps({required this.progress});

  final SessionLoadProgress progress;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final withApproval = progress.approvalSeen || progress.stage == SessionLoadStage.approval;
    final steps = [
      (SessionLoadStage.connecting, l.sessionLoadStepServer),
      (SessionLoadStage.authenticating, l.sessionLoadStepSecure),
      if (withApproval) (SessionLoadStage.approval, l.sessionLoadStepApproval),
      (SessionLoadStage.picture, l.sessionLoadStepPicture),
    ];
    final current = steps.indexWhere((s) => s.$1 == progress.stage);
    return Semantics(
      container: true,
      label: '${current + 1} / ${steps.length}: ${steps[current].$2}',
      child: ExcludeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < steps.length; i++)
              Expanded(
                child: _Step(
                  label: steps[i].$2,
                  state: i < current
                      ? _StepState.done
                      : (i == current
                            ? (progress.failed ? _StepState.failed : _StepState.current)
                            : _StepState.todo),
                  leadFilled: i <= current,
                  first: i == 0,
                  last: i == steps.length - 1,
                  trailFilled: i < current,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _StepState { done, current, failed, todo }

class _Step extends StatelessWidget {
  const _Step({
    required this.label,
    required this.state,
    required this.leadFilled,
    required this.trailFilled,
    required this.first,
    required this.last,
  });

  final String label;
  final _StepState state;
  final bool leadFilled;
  final bool trailFilled;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    Widget line(bool filled, bool hidden) => Expanded(
      child: AnimatedContainer(
        duration: KdTokens.slow,
        curve: KdTokens.curve,
        height: 2,
        color: hidden ? Colors.transparent : (filled ? t.accent : t.outlineStrong),
      ),
    );
    return Column(
      children: [
        Row(
          children: [
            line(leadFilled, first),
            _Dot(state: state),
            line(trailFilled, last),
          ],
        ),
        const SizedBox(height: KdTokens.s8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            style: text.labelMedium!.copyWith(
              color: switch (state) {
                _StepState.todo => t.textTertiary,
                _StepState.failed => t.danger,
                _ => t.textPrimary,
              },
              fontWeight: switch (state) {
                _StepState.current || _StepState.failed => FontWeight.w600,
                _ => FontWeight.w500,
              },
              height: 1.25,
            ),
          ),
        ),
      ],
    );
  }
}

class _Dot extends StatefulWidget {
  const _Dot({required this.state});

  final _StepState state;

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_Dot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final still = MediaQuery.disableAnimationsOf(context);
    if (widget.state == _StepState.current && !still) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    const size = 22.0;
    final done = widget.state == _StepState.done;
    final failed = widget.state == _StepState.failed;
    final current = widget.state == _StepState.current;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (current)
            AnimatedBuilder(
              animation: _pulse,
              builder: (context, _) => Container(
                width: size * (0.62 + 0.38 * _pulse.value),
                height: size * (0.62 + 0.38 * _pulse.value),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: t.accent.withValues(alpha: 0.28 * (1 - _pulse.value)),
                ),
              ),
            ),
          AnimatedContainer(
            duration: KdTokens.slow,
            curve: KdTokens.curve,
            width: current ? 14 : (done || failed ? 20 : 12),
            height: current ? 14 : (done || failed ? 20 : 12),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: failed ? t.danger : (done || current ? t.accent : t.canvas),
              border: Border.all(
                color: failed ? t.danger : (done || current ? t.accent : t.outlineStrong),
                width: 2,
              ),
            ),
            child: done
                ? Icon(Icons.check_rounded, size: 14, color: t.onAccent)
                : (failed ? Icon(Icons.close_rounded, size: 14, color: t.onAccent) : null),
          ),
        ],
      ),
    );
  }
}

/// What might be holding a step up and what can be done, with the time that has
/// passed and a way to give up. Only the button takes the pointer.
class _SlowHint extends StatelessWidget {
  const _SlowHint({super.key, required this.message, required this.elapsed, this.onCancel});

  final String message;
  final String elapsed;
  final VoidCallback? onCancel;

  /// Height of the row at the foot of the card, for the time and the button.
  static const double _footer = 40;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      child: Stack(
        children: [
          IgnorePointer(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s16,
                KdTokens.s12,
                KdTokens.s12,
                KdTokens.s8,
              ),
              decoration: BoxDecoration(
                color: t.surfaceRaised.withValues(alpha: t.isDark ? 0.82 : 0.9),
                borderRadius: BorderRadius.circular(KdTokens.rCard),
                border: Border.all(color: t.outline),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(Icons.hourglass_bottom_rounded, size: 18, color: t.warning),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          message,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary, height: 1.45),
                        ),
                        SizedBox(
                          height: _footer,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              elapsed,
                              style: text.bodySmall!.copyWith(
                                color: t.textTertiary,
                                fontFeatures: KdTheme.tabularFigures,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (onCancel != null)
            Positioned(
              right: KdTokens.s12,
              bottom: KdTokens.s8,
              height: _footer,
              child: TextButton(
                key: const ValueKey('session-loading-cancel'),
                onPressed: onCancel,
                child: Text(l.sessionLoadCancel),
              ),
            ),
        ],
      ),
    );
  }
}
