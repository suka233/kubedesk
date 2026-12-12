import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_match_window.dart';

/// How long the picture has to be adjusted to a new window size before the card
/// comes up: most adjustments are done in less than that, and the window being
/// dragged must not flash a card at every pause.
const Duration kMatchAdjustCardDelay = Duration(milliseconds: 500);

/// After this long without an answer the card says that it is slow.
const Duration kMatchSlowAfter = Duration(seconds: 8);

/// After this long, a step that cannot be cancelled says what can be done.
const Duration kMatchStuckAfter = Duration(seconds: 20);

/// What the matching of the window is doing, as far as the card is concerned.
enum MatchTransitionStep { opening, takingOver, adjusting, canceling, closing }

/// The step [match] is at, or null while the picture is live.
MatchTransitionStep? matchTransitionStepOf(SessionMatchWindow match) => switch (match.phase) {
  MatchWindowPhase.opening =>
    match.takingOver ? MatchTransitionStep.takingOver : MatchTransitionStep.opening,
  MatchWindowPhase.adjusting => MatchTransitionStep.adjusting,
  MatchWindowPhase.canceling => MatchTransitionStep.canceling,
  MatchWindowPhase.closing => MatchTransitionStep.closing,
  MatchWindowPhase.closed || MatchWindowPhase.matched => null,
};

/// What the card says at a step: the title, the line under it and the icon. The
/// size is the one that was asked for, in pixels.
({String title, String detail, IconData icon}) matchTransitionTexts(
  AppLocalizations l,
  MatchTransitionStep step,
  MatchWindowSize? size,
) {
  final withSize = size != null;
  return switch (step) {
    MatchTransitionStep.opening => (
      title: withSize
          ? l.sessionMatchOpeningTo(size.width, size.height)
          : '${l.sessionMatchTitle}…',
      detail: l.sessionMatchOpeningDetail,
      icon: Icons.aspect_ratio_rounded,
    ),
    MatchTransitionStep.takingOver => (
      title: l.sessionMatchTakingOver,
      detail: l.sessionMatchTakingOverDetail,
      icon: Icons.swap_horiz_rounded,
    ),
    MatchTransitionStep.adjusting => (
      title: withSize
          ? l.sessionMatchAdjustingTo(size.width, size.height)
          : '${l.sessionMatchTitle}…',
      detail: l.sessionMatchAdjustingDetail,
      icon: Icons.open_in_full_rounded,
    ),
    MatchTransitionStep.canceling => (
      title: l.sessionMatchCanceling,
      detail: l.sessionMatchCancelingDetail,
      icon: Icons.undo_rounded,
    ),
    MatchTransitionStep.closing => (
      title: l.sessionMatchClosing,
      detail: l.sessionMatchClosingDetail,
      icon: Icons.restore_rounded,
    ),
  };
}

/// The layer over the picture while matching the window changes the screen of
/// the other computer: the picture from before stays, darkened, and a card in
/// the middle says what is going on, with the size asked for, and Cancel where
/// it can still be cancelled.
///
/// It covers the picture, so that a click on it goes nowhere. The pointer shows
/// that, and a click on the dark part makes the card shake once, so that the
/// user sees the click was heard and refused. Nothing the layer does keeps the
/// logic from discarding the input as well.
///
/// The layer is there as long as [SessionMatchWindow.blocksInput] is; an
/// adjustment of the size gets it only when it takes more than
/// [kMatchAdjustCardDelay]. It comes in and goes out quickly, so that a match
/// that is done in two seconds does not feel slower for it; one that takes ten
/// says that the connection is slow, and a step that cannot be cancelled says
/// how to get out of it.
class MatchTransitionLayer extends StatefulWidget {
  const MatchTransitionLayer({super.key, required this.match, this.cancelFocus});

  final SessionMatchWindow match;

  /// The keyboard focus of the Cancel button, for the page to move the keyboard
  /// there while the match can be cancelled.
  final FocusNode? cancelFocus;

  @override
  State<MatchTransitionLayer> createState() => _MatchTransitionLayerState();
}

class _MatchTransitionLayerState extends State<MatchTransitionLayer> with TickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: KdTokens.medium,
    reverseDuration: KdTokens.fast + const Duration(milliseconds: 20),
  )..addStatusListener(_onFade);
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );

  /// What the card shows. It is kept while it goes out.
  _Content? _content;
  bool _wanted = false;
  bool _slow = false;
  bool _stuck = false;
  Timer? _delay;
  Timer? _slowTimer;
  Timer? _stuckTimer;

  bool get _reduced => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void initState() {
    super.initState();
    widget.match.addListener(_onMatch);
    _sync();
  }

  @override
  void didUpdateWidget(MatchTransitionLayer old) {
    super.didUpdateWidget(old);
    if (old.match != widget.match) {
      old.match.removeListener(_onMatch);
      widget.match.addListener(_onMatch);
      _sync();
    }
  }

  @override
  void dispose() {
    widget.match.removeListener(_onMatch);
    _delay?.cancel();
    _slowTimer?.cancel();
    _stuckTimer?.cancel();
    _fade.dispose();
    _shake.dispose();
    super.dispose();
  }

  void _onMatch() {
    if (!mounted) return;
    setState(_sync);
  }

  void _onFade(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_wanted && _content != null && mounted) {
      setState(() => _content = null);
    }
  }

  /// Takes in what the match is doing now. Called where the state is being
  /// changed anyway.
  void _sync() {
    final match = widget.match;
    final step = match.blocksInput ? matchTransitionStepOf(match) : null;
    if (step == null) {
      _delay?.cancel();
      _delay = null;
      _slowTimer?.cancel();
      _stuckTimer?.cancel();
      if (_wanted) {
        // It goes out, and then it is gone.
        _wanted = false;
        _fade.reverse();
      } else if (_fade.isDismissed) {
        _content = null;
      }
      return;
    }
    final stepChanged = _content?.step != step;
    _content = _Content(step: step, size: match.target, cancelable: match.canCancel);
    if (stepChanged) {
      _slow = false;
      _stuck = false;
      _startWaits();
    }
    if (_wanted) return;
    if (step == MatchTransitionStep.adjusting) {
      // Not for the adjustment that is over before anybody could read it.
      _delay ??= Timer(kMatchAdjustCardDelay, () {
        _delay = null;
        if (mounted && _content != null) setState(_present);
      });
    } else {
      _delay?.cancel();
      _delay = null;
      _present();
    }
  }

  void _present() {
    _wanted = true;
    _fade.forward();
  }

  void _startWaits() {
    _slowTimer?.cancel();
    _stuckTimer?.cancel();
    _slowTimer = Timer(kMatchSlowAfter, () {
      if (mounted) setState(() => _slow = true);
    });
    _stuckTimer = Timer(kMatchStuckAfter, () {
      if (mounted) setState(() => _stuck = true);
    });
  }

  /// A click on the dark part: the card shakes, once.
  void _refuse() {
    if (_reduced) return;
    _shake.forward(from: 0);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        widget.match.canCancel) {
      unawaited(widget.match.cancel());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    if (content == null || (!_wanted && _fade.isDismissed)) {
      return const SizedBox.shrink(key: ValueKey('match-transition-off'));
    }
    final t = context.kd;
    final curved = CurvedAnimation(parent: _fade, curve: KdTokens.curve);
    return Stack(
      key: const ValueKey('match-transition'),
      fit: StackFit.expand,
      children: [
        FadeTransition(
          opacity: _fade,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => _refuse(),
            // The pointer says that nothing is done here now.
            child: MouseRegion(
              key: const ValueKey('match-transition-scrim'),
              cursor: SystemMouseCursors.forbidden,
              child: ColoredBox(color: t.scrim),
            ),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = math.max(0.0, math.min(400.0, constraints.maxWidth - 2 * KdTokens.s16));
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(KdTokens.s16),
                child: FadeTransition(
                  opacity: curved,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
                    child: AnimatedBuilder(
                      animation: _shake,
                      builder: (context, child) => Transform.translate(
                        offset: Offset(_shakeOffset(_shake.value), 0),
                        child: child,
                      ),
                      // Short windows shrink the card instead of cutting it.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: _onKey,
                          child: _Card(
                            key: const ValueKey('match-transition-card'),
                            width: width,
                            content: content,
                            slow: _slow,
                            stuck: _stuck,
                            reduced: _reduced,
                            cancelFocus: widget.cancelFocus,
                            onCancel: () => unawaited(widget.match.cancel()),
                          ),
                        ),
                      ),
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

  /// A short shake that dies away: how a card says no.
  static double _shakeOffset(double v) => math.sin(v * 3 * 2 * math.pi) * (1 - v) * 7;
}

@immutable
class _Content {
  const _Content({required this.step, required this.size, required this.cancelable});

  final MatchTransitionStep step;
  final MatchWindowSize? size;
  final bool cancelable;
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.width,
    required this.content,
    required this.slow,
    required this.stuck,
    required this.reduced,
    required this.cancelFocus,
    required this.onCancel,
  });

  final double width;
  final _Content content;
  final bool slow;
  final bool stuck;
  final bool reduced;
  final FocusNode? cancelFocus;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final words = matchTransitionTexts(l, content.step, content.size);
    // What a wait that goes on says; where nothing can be cancelled, how to get
    // out of it.
    final wait = stuck && !content.cancelable
        ? l.sessionMatchStuckWait
        : slow
        ? l.sessionMatchSlowWait
        : null;
    return MouseRegion(
      cursor: SystemMouseCursors.basic,
      child: Semantics(
        container: true,
        liveRegion: true,
        label: '${words.title}. ${words.detail}',
        child: Container(
          width: width,
          padding: const EdgeInsets.fromLTRB(
            KdTokens.s20,
            KdTokens.s20,
            KdTokens.s20,
            KdTokens.s16,
          ),
          decoration: BoxDecoration(
            color: t.surfaceRaised,
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.55 : 0.2),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: _Mark(icon: words.icon, reduced: reduced),
                  ),
                  const SizedBox(width: KdTokens.s16),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: reduced ? Duration.zero : KdTokens.fast,
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.topLeft,
                        children: [...previous, ?current],
                      ),
                      child: Column(
                        key: ValueKey(content.step),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              words.title,
                              key: const ValueKey('match-transition-title'),
                              style: text.titleMedium!.copyWith(
                                fontFeatures: KdTheme.tabularFigures,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            words.detail,
                            key: const ValueKey('match-transition-detail'),
                            style: text.bodyMedium!.copyWith(color: t.textSecondary),
                          ),
                          if (content.size?.hiDpi ?? false) ...[
                            const SizedBox(height: KdTokens.s12),
                            const _HiDpiTag(),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              _Collapsing(
                animate: !reduced,
                child: wait == null
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: KdTokens.s16),
                        child: Container(
                          key: const ValueKey('match-transition-wait'),
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: t.surfaceSunken,
                            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: Icon(
                                  Icons.hourglass_empty_rounded,
                                  size: 16,
                                  color: t.textTertiary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  wait,
                                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
              _Collapsing(
                animate: !reduced,
                child: content.cancelable
                    ? Padding(
                        padding: const EdgeInsets.only(top: KdTokens.s16),
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: OutlinedButton(
                            key: const ValueKey('match-transition-cancel'),
                            focusNode: cancelFocus,
                            onPressed: onCancel,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(l.actionCancel),
                                const SizedBox(width: 10),
                                const ExcludeSemantics(child: KdKeyCap('Esc')),
                              ],
                            ),
                          ),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What grows or shrinks to the room its [child] takes, unless there is to be
/// no motion.
class _Collapsing extends StatelessWidget {
  const _Collapsing({required this.animate, required this.child});

  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) => animate
      ? AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: child,
        )
      : child;
}

/// The icon of the step, in a soft disc with a ring that turns around it.
class _Mark extends StatelessWidget {
  const _Mark({required this.icon, required this.reduced});

  final IconData icon;
  final bool reduced;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox.square(
      dimension: 48,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
            child: Icon(icon, size: 20, color: t.accent),
          ),
          SizedBox.square(
            dimension: 48,
            child: CircularProgressIndicator(
              // Still, for whoever asked the system for less motion.
              value: reduced ? 0.25 : null,
              strokeWidth: 2.5,
              color: t.accent,
              backgroundColor: t.accent.withValues(alpha: 0.14),
              strokeCap: StrokeCap.round,
            ),
          ),
        ],
      ),
    );
  }
}

/// "HiDPI", where the size asked for is of a screen with sharper pixels.
class _HiDpiTag extends StatelessWidget {
  const _HiDpiTag();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      key: const ValueKey('match-transition-hidpi'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rSmall),
      ),
      child: Text(
        'HiDPI',
        style: Theme.of(
          context,
        ).textTheme.labelSmall!.copyWith(color: t.accent, fontWeight: FontWeight.w600),
      ),
    );
  }
}
