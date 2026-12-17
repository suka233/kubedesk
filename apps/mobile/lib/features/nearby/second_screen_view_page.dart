import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../shell/mobile_theme.dart';
import '../../shell/screen_awake.dart';
import '../session/remote_surface.dart';
import '../session/second_screen_input.dart';
import '../session/session_live.dart';
import '../session/touch_engine.dart';
import '../session/view_controller.dart';

/// Name of the route of the second screen.
const String secondScreenViewRouteName = 'second-screen-view';

/// How long the bar of the way out stays after it was asked for.
const Duration kSecondScreenBarStay = Duration(seconds: 4);

/// This device as the second screen of a computer: the picture of that computer's extra screen,
/// the whole screen, and nothing else. The input is that of a screen: a finger works it directly
/// (tap, drag, two-finger scroll with its momentum, a two-finger tap or a long press for the
/// right button), a stylus sends its pressure, tilt and hover where the computer takes them and
/// is a mouse where it does not, and a turn of the screen or a new window size is reported by
/// the page that opens this one ([SecondScreenInput] does the mapping).
///
/// Only a small handle at the top edge is there all the time. A touch on it brings up a bar with
/// the way out, which goes away again by itself. While the connection is gone and coming back, a
/// veil says so and keeps the touches from reaching a screen that is not there. The screen stays
/// on for as long as the page is.
class SecondScreenViewPage extends StatefulWidget {
  const SecondScreenViewPage({
    super.key,
    required this.screen,
    this.barStays = kSecondScreenBarStay,
  });

  final SecondScreenSession screen;

  /// How long the bar stays; tests make it short.
  final Duration barStays;

  @override
  State<SecondScreenViewPage> createState() => _SecondScreenViewPageState();
}

class _SecondScreenViewPageState extends State<SecondScreenViewPage> with WidgetsBindingObserver {
  late final RemoteSession _session = widget.screen.session!;
  late final SessionLive _live = SessionLive(_session);
  late final RemoteViewController _view = RemoteViewController();
  late final TouchEngine _engine;
  late final SecondScreenInput _input;
  final GlobalKey _surfaceKey = GlobalKey(debugLabel: 'second screen surface');
  StreamSubscription<void>? _geometry;
  StreamSubscription<KdPencilHover>? _pencilHover;
  Timer? _hide;
  bool _barShown = false;
  late SecondScreenPhase _phase = widget.screen.currentPhase;
  StreamSubscription<SecondScreenPhase>? _phases;

  /// Nothing may be sent: view only was chosen, the computer allows no input or is restarting,
  /// the link is down, or the connection is gone and coming back.
  bool get _inputBlocked =>
      _live.viewOnly.value ||
      !_live.allowsInput ||
      _live.assistState.waitingRestart ||
      _live.linkDown ||
      _phase != SecondScreenPhase.live;

  /// The picture on show is the one the computer's screen has now: while a turned or resized
  /// screen waits for its new picture, a finger would land where the old one was.
  bool get _pictureMatches {
    final session = _session;
    if (session case final SessionFrameGeometry geometry) {
      final displayed = geometry.presentedFrameSize;
      final expected = _live.currentDisplay;
      return expected != null &&
          displayed != null &&
          secondScreenPictureMatches(
            displayed,
            Size(expected.width.toDouble(), expected.height.toDouble()),
          );
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _engine = TouchEngine(
      view: _view,
      sink: SessionMouseSink(_session),
      mode: TouchMode.direct,
    )..viewOnly = _inputBlocked;
    final session = _session;
    _input = SecondScreenInput(
      view: _view,
      mouse: SessionMouseSink(session),
      platform: defaultTargetPlatform,
      canSend: () => _live.connected && !_inputBlocked && _pictureMatches,
      naturalScroll: () => MobilePrefs.instance.naturalScroll,
      moveCursor: _engine.syncCursor,
      pen: session is SecondScreenPenAccess ? session as SecondScreenPenAccess : null,
    );
    _live.viewOnly.addListener(_onInputBlock);
    _live.grants?.addListener(_onInputBlock);
    _live.assist?.addListener(_onInputBlock);
    _live.link?.addListener(_onInputBlock);
    _live.state.addListener(_onState);
    _live.activeDisplay.addListener(_onDisplayChanged);
    _live.displays.addListener(_onGeometry);
    if (session case final SessionFrameGeometry geometry) {
      _geometry = geometry.framePresentationChanges.listen((_) => _onGeometry());
    }
    if (defaultTargetPlatform == TargetPlatform.iOS && _input.pen?.supportsPen == true) {
      _pencilHover = KdTexture.pencilHover.listen((event) {
        final box = _surfaceKey.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached) return;
        _input.penHover(
          box.globalToLocal(event.position),
          left: event.left,
          tilt: event.tilt,
          orientation: event.orientation,
        );
      });
    }
    _phases = widget.screen.phase.listen((phase) {
      if (!mounted) return;
      setState(() => _phase = phase);
      _onInputBlock();
    });
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(ScreenAwake.hold());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    unawaited(_phases?.cancel());
    unawaited(_geometry?.cancel());
    unawaited(_pencilHover?.cancel());
    _live.viewOnly.removeListener(_onInputBlock);
    _live.grants?.removeListener(_onInputBlock);
    _live.assist?.removeListener(_onInputBlock);
    _live.link?.removeListener(_onInputBlock);
    _live.state.removeListener(_onState);
    _live.activeDisplay.removeListener(_onDisplayChanged);
    _live.displays.removeListener(_onGeometry);
    _input.dispose();
    _engine.dispose();
    _live.dispose();
    _view.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(ScreenAwake.release());
    super.dispose();
  }

  void _onInputBlock() {
    _input.cancelAll();
    _engine
      ..cancelAll()
      ..viewOnly = _inputBlocked;
  }

  void _onState() {
    if (_live.state.value.kind != SessionStateKind.connected) _input.cancelAll();
  }

  /// Another display: what a finger was doing on the old one is over.
  void _onDisplayChanged() {
    _input.cancelAll();
    _engine
      ..cancelAll()
      ..resetCursor();
    if (mounted) setState(() {});
  }

  void _onGeometry() {
    if (!_pictureMatches) _input.cancelAll();
    if (mounted) setState(() {});
  }

  /// Fingers cannot be tracked while the app is in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _input.cancelAll();
    _engine.cancelAll();
  }

  void _showBar() {
    _hide?.cancel();
    if (!_barShown) setState(() => _barShown = true);
    _hide = Timer(widget.barStays, () {
      if (mounted) setState(() => _barShown = false);
    });
  }

  void _hideBar() {
    _hide?.cancel();
    if (_barShown) setState(() => _barShown = false);
  }

  /// Leaves the second screen: it is stopped, and the page goes with it.
  Future<void> _leave() async {
    try {
      await widget.screen.stop();
    } on Object {
      // It was over already.
    }
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final reconnecting = _phase == SecondScreenPhase.reconnecting;
    final ended = _phase == SecondScreenPhase.ended;
    return Scaffold(
      key: const ValueKey('second-screen-view'),
      backgroundColor: t.videoBackdrop,
      body: Stack(
        fit: StackFit.expand,
        children: [
          RemoteSurface(
            key: _surfaceKey,
            session: _session,
            live: _live,
            view: _view,
            engine: _engine,
            secondScreenInput: _input,
            // The host's own mouse can move onto this screen, and some hosts send
            // frames without the pointer, so draw it from the reported position.
            showRemoteCursor: true,
          ),
          if (reconnecting || ended) _Veil(name: widget.screen.peerName, ended: ended),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  _Handle(onTap: _barShown ? _hideBar : _showBar, shown: _barShown),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      KdTokens.s12,
                      KdTokens.s4,
                      KdTokens.s12,
                      0,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: IgnorePointer(
                        ignoring: !_barShown,
                        child: AnimatedSlide(
                          duration: KdTokens.medium,
                          curve: KdTokens.curve,
                          offset: _barShown ? Offset.zero : const Offset(0, -1.4),
                          child: AnimatedOpacity(
                            duration: KdTokens.medium,
                            opacity: _barShown ? 1 : 0,
                            child: _Bar(
                              name: widget.screen.peerName,
                              onLeave: () => unawaited(_leave()),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The small grip at the top edge that brings the bar of the way out up. It is faint, so that it
/// does not draw the eye, and its touch area is as big as any button.
class _Handle extends StatelessWidget {
  const _Handle({required this.onTap, required this.shown});

  final VoidCallback onTap;
  final bool shown;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Semantics(
      button: true,
      label: l.secondViewerHandle,
      excludeSemantics: true,
      child: GestureDetector(
        key: const ValueKey('second-screen-handle'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        // A short pull down does what a tap does.
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 200) onTap();
        },
        child: SizedBox(
          width: 120,
          height: kdMinTouchTarget,
          child: Center(
            child: AnimatedContainer(
              duration: KdTokens.fast,
              width: shown ? 44 : 40,
              height: 5,
              // Light, with a dark edge: it sits over a picture, which is dark in either theme but
              // can have a bright window at its top edge.
              decoration: BoxDecoration(
                color: const Color(0xFFFFFFFF).withValues(alpha: shown ? 0.8 : 0.5),
                borderRadius: BorderRadius.circular(3),
                boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 2)],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bar of the way out: whose second screen this is, and the button that leaves it.
class _Bar extends StatelessWidget {
  const _Bar({required this.name, required this.onLeave});

  final String name;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.secondViewerTitle(name),
      child: Material(
        key: const ValueKey('second-screen-bar'),
        color: t.surfaceRaised.withValues(alpha: 0.96),
        elevation: 4,
        shadowColor: const Color(0x66000000),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard + 2),
          side: BorderSide(color: t.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s12, KdTokens.s8, KdTokens.s8, KdTokens.s8),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(Icons.add_to_queue_rounded, size: 20, color: t.accent),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.secondViewerTitle(name),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleSmall!.copyWith(color: t.textPrimary),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('second-screen-leave'),
                style: TextButton.styleFrom(
                  foregroundColor: t.danger,
                  minimumSize: const Size(0, kdMinTouchTarget),
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                ),
                onPressed: onLeave,
                icon: const Icon(Icons.logout_rounded, size: 20),
                label: Text(l.secondViewerExit),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What lies over the picture while the connection comes back, and after the second screen ended.
class _Veil extends StatelessWidget {
  const _Veil({required this.name, required this.ended});

  final String name;
  final bool ended;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    // Over a picture that is dark in either theme: the dark theme's colours.
    return Theme(
      data: mobileTheme(KdTheme.dark()),
      child: Builder(
        builder: (context) {
          final t = context.kd;
          final text = Theme.of(context).textTheme;
          return AbsorbPointer(
            child: ColoredBox(
              key: const ValueKey('second-screen-veil'),
              color: t.videoBackdrop.withValues(alpha: 0.78),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(KdTokens.s24),
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (ended)
                          Icon(Icons.add_to_queue_rounded, size: 32, color: t.textTertiary)
                        else
                          const SizedBox.square(
                            dimension: 28,
                            child: CircularProgressIndicator(strokeWidth: 3),
                          ),
                        const SizedBox(height: KdTokens.s16),
                        Text(
                          ended ? l.secondViewerEnded : l.secondViewerReconnecting(name),
                          textAlign: TextAlign.center,
                          style: text.titleMedium!.copyWith(color: t.textPrimary),
                        ),
                        if (!ended) ...[
                          const SizedBox(height: KdTokens.s8),
                          Text(
                            l.secondViewerReconnectingBody,
                            textAlign: TextAlign.center,
                            style: text.bodyMedium!.copyWith(color: t.textSecondary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
