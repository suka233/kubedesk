import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../windowing/window_controls.dart';
import '../session/remote_video_view.dart';
import '../session/session_input_state.dart';
import '../session/session_streams.dart';
import '../session/video_geometry.dart';

/// Height of the strip at the top of the picture in which the pointer brings the bar out
/// while the picture can be operated (there the pointer is the other computer's, and moving it
/// must not bring the bar out all the time).
const double kCastViewerEdge = 64;

/// The picture of a cast that this computer receives, as the window shows it: the whole window,
/// no toolbar. A small bar comes out when the pointer moves (while the picture cannot be
/// operated) or reaches the top edge (while it can), says who casts what, and offers to stop
/// receiving and to leave full screen. It goes away again by itself.
class CastViewPage extends StatefulWidget {
  const CastViewPage({
    super.key,
    required this.cast,
    this.hideAfter = const Duration(seconds: 3),
  });

  final IncomingCast cast;

  /// How long the bar stays after the pointer rests.
  final Duration hideAfter;

  @override
  State<CastViewPage> createState() => _CastViewPageState();
}

class _CastViewPageState extends State<CastViewPage> {
  late final SessionLive _live = SessionLive(widget.cast.session);
  late final InputBlockLive _inputBlock = InputBlockLive(_live, null);
  final FocusNode _focus = FocusNode(debugLabel: 'cast picture');
  Timer? _hide;
  bool _barVisible = true;
  bool _overBar = false;

  /// The first picture is on its way to the screen; until then the window says it waits.
  bool _pictureShown = false;

  bool get _canOperate => widget.cast.controlAllowed;

  @override
  void initState() {
    super.initState();
    // The bar is there when the cast opens, so that what it offers is seen once.
    _scheduleHide();
    unawaited(
      widget.cast.firstFrame.then((shown) {
        if (mounted && shown) setState(() => _pictureShown = true);
      }),
    );
  }

  @override
  void dispose() {
    _hide?.cancel();
    _focus.dispose();
    _inputBlock.dispose();
    _live.dispose();
    super.dispose();
  }

  void _reveal() {
    _hide?.cancel();
    if (!_barVisible) setState(() => _barVisible = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(widget.hideAfter, () {
      if (mounted && !_overBar) setState(() => _barVisible = false);
    });
  }

  void _onPointer(PointerEvent event) {
    // A picture that can be operated keeps the pointer for the other computer: only the top
    // edge brings the bar out.
    if (_canOperate && event.localPosition.dy > kCastViewerEdge) return;
    _reveal();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final cast = widget.cast;
    return ColoredBox(
      color: t.videoBackdrop,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: _onPointer,
        onPointerDown: _onPointer,
        onPointerMove: _onPointer,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RemoteVideoView(
              session: cast.session,
              live: _live,
              scaleMode: VideoScaleMode.fit,
              focusNode: _focus,
              inputBlock: _inputBlock,
              onBlockedInput: (_) => _reveal(),
            ),
            ListenableBuilder(
              listenable: _live.state,
              builder: (context, _) {
                if (_live.state.value.isClosed) {
                  return _Overlay(text: context.l10n.castViewerEnded);
                }
                if (!_pictureShown) {
                  return IgnorePointer(child: _Overlay(text: context.l10n.castViewerWaiting));
                }
                return const SizedBox.shrink();
              },
            ),
            // Where the picture can be operated the bar does not come out by itself: a faint mark at
            // the top says where it is.
            if (_canOperate)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Center(
                  child: _BarHandle(shown: !_barVisible, onTap: _reveal),
                ),
              ),
            Positioned(
              top: KdTokens.s16,
              left: KdTokens.s16,
              right: KdTokens.s16,
              child: Center(
                child: MouseRegion(
                  onEnter: (_) {
                    _overBar = true;
                    _hide?.cancel();
                  },
                  onExit: (_) {
                    _overBar = false;
                    _scheduleHide();
                  },
                  child: _CastBar(cast: cast, visible: _barVisible, onShow: _reveal),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small mark at the top edge of a picture that can be operated, for the bar that is out of
/// sight: the pointer on it, or a click, brings the bar out.
class _BarHandle extends StatelessWidget {
  const _BarHandle({required this.shown, required this.onTap});

  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        duration: KdTokens.medium,
        opacity: shown ? 0.55 : 0,
        child: MouseRegion(
          onEnter: (_) => onTap(),
          child: GestureDetector(
            key: const ValueKey('cast-viewer-handle'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              width: 56,
              height: 18,
              decoration: BoxDecoration(
                color: t.surfaceRaised.withValues(alpha: 0.9),
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10)),
                border: Border.all(color: t.outline),
              ),
              child: Icon(Icons.expand_more_rounded, size: 16, color: t.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

class _Overlay extends StatelessWidget {
  const _Overlay({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      color: t.videoBackdrop.withValues(alpha: 0.78),
      alignment: Alignment.center,
      child: Semantics(
        liveRegion: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: KdTokens.s12),
            Text(
              text,
              style: Theme.of(context).textTheme.titleMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// The floating bar: the cast, whether the picture can be operated, and the two buttons.
class _CastBar extends StatelessWidget {
  const _CastBar({required this.cast, required this.visible, required this.onShow});

  final IncomingCast cast;
  final bool visible;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final controls = WindowScope.of(context);
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        offset: visible ? Offset.zero : const Offset(0, -1.2),
        child: AnimatedOpacity(
          duration: KdTokens.medium,
          opacity: visible ? 1 : 0,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // In a small window the bar keeps only icons for what is not the name.
              final compact = constraints.maxWidth < 620;
              final mode = cast.controlAllowed ? l.castViewerCanControl : l.castViewerViewOnly;
              final modeIcon = cast.controlAllowed
                  ? Icons.touch_app_outlined
                  : Icons.visibility_outlined;
              return Semantics(
                container: true,
                liveRegion: true,
                label: l.castViewerTitle(cast.fromName, cast.sourceName),
                child: Container(
                  key: const ValueKey('cast-viewer-bar'),
                  constraints: const BoxConstraints(maxWidth: 760),
                  padding: const EdgeInsets.fromLTRB(KdTokens.s16, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: t.surfaceRaised.withValues(alpha: 0.96),
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: t.outline),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: t.isDark ? 0.55 : 0.2),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cast_connected_rounded, size: 18, color: t.accent),
                      const SizedBox(width: KdTokens.s8),
                      Flexible(
                        child: Text(
                          l.castViewerTitle(cast.fromName, cast.sourceName),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelLarge!.copyWith(color: t.textPrimary),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      compact
                          ? Tooltip(
                              message: mode,
                              child: Icon(
                                modeIcon,
                                key: const ValueKey('cast-viewer-mode'),
                                size: 18,
                                color: cast.controlAllowed ? t.warning : t.textTertiary,
                              ),
                            )
                          : KdStatusPill(
                              key: const ValueKey('cast-viewer-mode'),
                              label: mode,
                              tone: cast.controlAllowed ? KdTone.warning : KdTone.neutral,
                              icon: modeIcon,
                              dot: false,
                            ),
                      const SizedBox(width: KdTokens.s8),
                      ValueListenableBuilder<bool>(
                        valueListenable: controls.fullscreen,
                        builder: (context, full, _) => KdIconButton(
                          key: const ValueKey('cast-viewer-fullscreen'),
                          icon: full ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                          tooltip: full ? l.castViewerExitFullscreen : l.castViewerEnterFullscreen,
                          size: 34,
                          iconSize: 20,
                          onPressed: () => unawaited(controls.setFullscreen(!full)),
                        ),
                      ),
                      const SizedBox(width: 2),
                      if (compact)
                        KdIconButton(
                          key: const ValueKey('cast-viewer-stop'),
                          icon: Icons.stop_circle_outlined,
                          tooltip: l.castStopReceiving,
                          tone: KdTone.danger,
                          size: 34,
                          iconSize: 20,
                          onPressed: () => unawaited(cast.stop().catchError((Object _) {})),
                        )
                      else
                        TextButton.icon(
                          key: const ValueKey('cast-viewer-stop'),
                          style: TextButton.styleFrom(
                            foregroundColor: t.danger,
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          onPressed: () => unawaited(cast.stop().catchError((Object _) {})),
                          icon: const Icon(Icons.stop_circle_outlined, size: 18),
                          label: Text(l.castStopReceiving),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
