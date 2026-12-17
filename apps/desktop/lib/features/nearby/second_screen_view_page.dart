import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/remote_video_view.dart';
import '../session/session_input_state.dart';
import '../session/session_load_watch.dart';
import '../session/session_streams.dart';
import '../session/video_geometry.dart';

/// The picture of a second screen this computer is: the whole window, nothing over it but a
/// small way out in the corner. The mouse and the keyboard work on the other computer, as on any
/// of its screens. While the link comes back a veil says so, and when the second screen is over
/// the window says that.
class SecondScreenViewPage extends StatefulWidget {
  const SecondScreenViewPage({super.key, required this.screen});

  final SecondScreenSession screen;

  @override
  State<SecondScreenViewPage> createState() => _SecondScreenViewPageState();
}

class _SecondScreenViewPageState extends State<SecondScreenViewPage> {
  late final RemoteSession _session = widget.screen.session!;
  late final SessionLive _live = SessionLive(_session);
  late final SessionLoadWatch _load = SessionLoadWatch(_session, _live);
  late final InputBlockLive _inputBlock = InputBlockLive(_live, null);
  final FocusNode _focus = FocusNode(debugLabel: 'second screen picture');
  StreamSubscription<SecondScreenPhase>? _phaseSub;
  late SecondScreenPhase _phase = widget.screen.currentPhase;

  @override
  void initState() {
    super.initState();
    _phaseSub = widget.screen.phase.listen((phase) {
      if (mounted) setState(() => _phase = phase);
    });
  }

  @override
  void dispose() {
    unawaited(_phaseSub?.cancel());
    _focus.dispose();
    _inputBlock.dispose();
    _load.dispose();
    _live.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final name = widget.screen.peerName;
    return ColoredBox(
      color: t.videoBackdrop,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RemoteVideoView(
            session: _session,
            live: _live,
            scaleMode: VideoScaleMode.fit,
            focusNode: _focus,
            inputBlock: _inputBlock,
          ),
          ListenableBuilder(
            listenable: Listenable.merge([_live.state, _load]),
            builder: (context, _) {
              final l = context.l10n;
              if (_phase == SecondScreenPhase.ended || _live.state.value.isClosed) {
                return _Veil(
                  key: const ValueKey('second-viewer-ended'),
                  title: l.secondViewerEnded,
                  spinner: false,
                );
              }
              if (_phase == SecondScreenPhase.reconnecting) {
                return _Veil(
                  key: const ValueKey('second-viewer-reconnecting'),
                  title: l.secondViewerReconnecting(name),
                  body: l.secondViewerReconnectingBody,
                );
              }
              if (!_load.pictureReceived) {
                return IgnorePointer(child: _Veil(title: l.castViewerWaiting));
              }
              return const SizedBox.shrink();
            },
          ),
          Positioned(
            top: KdTokens.s8,
            right: KdTokens.s8,
            child: _ExitHandle(
              onExit: () => unawaited(widget.screen.stop().catchError((Object _) {})),
            ),
          ),
        ],
      ),
    );
  }
}

/// A veil over the picture with a sentence.
class _Veil extends StatelessWidget {
  const _Veil({super.key, required this.title, this.body, this.spinner = true});

  final String title;
  final String? body;
  final bool spinner;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      color: t.videoBackdrop.withValues(alpha: 0.82),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(KdTokens.s24),
      child: Semantics(
        liveRegion: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (spinner)
                const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              if (spinner) const SizedBox(height: KdTokens.s16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: text.titleMedium!.copyWith(color: t.textPrimary),
              ),
              if (body != null) ...[
                const SizedBox(height: KdTokens.s8),
                Text(
                  body!,
                  textAlign: TextAlign.center,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The way out: a small, faint mark in the corner that says what it is for when the pointer
/// comes near it.
class _ExitHandle extends StatelessWidget {
  const _ExitHandle({required this.onExit});

  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return KdHover(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => Semantics(
        button: true,
        label: l.secondViewerExit,
        child: GestureDetector(
          key: const ValueKey('second-viewer-exit'),
          behavior: HitTestBehavior.opaque,
          onTap: onExit,
          child: AnimatedOpacity(
            duration: KdTokens.medium,
            opacity: hovered ? 1 : 0.28,
            child: AnimatedContainer(
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: hovered ? 12 : 8),
              decoration: BoxDecoration(
                color: t.surfaceRaised.withValues(alpha: 0.96),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(color: t.outline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.close_fullscreen_rounded, size: 16, color: t.textSecondary),
                  if (hovered) ...[
                    const SizedBox(width: 6),
                    Text(
                      l.secondViewerExit,
                      style: Theme.of(
                        context,
                      ).textTheme.labelMedium!.copyWith(color: t.textPrimary),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
