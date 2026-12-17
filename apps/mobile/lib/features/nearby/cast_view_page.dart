import 'dart:async';

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart' show TouchMode;
import '../../shell/mobile_theme.dart';
import '../../shell/screen_awake.dart';
import '../session/remote_surface.dart';
import '../session/session_live.dart';
import '../session/touch_engine.dart';
import '../session/view_controller.dart';

/// Name of the route of the full-screen view of a cast that is received.
const String castViewRouteName = 'cast-view';

/// Puts the view of a received cast on the screen, and takes it away.
abstract final class CastViewer {
  static Route<void>? _route;
  static String? _sessionId;

  /// Shows [incoming] full screen, unless it is showing already.
  static void show(NavigatorState navigator, IncomingCast incoming) {
    if ((_route?.isActive ?? false) && _sessionId == incoming.sessionId) return;
    dismiss();
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      settings: const RouteSettings(name: castViewRouteName),
      builder: (_) => CastViewPage(incoming: incoming),
    );
    _route = route;
    _sessionId = incoming.sessionId;
    unawaited(
      navigator.push(route).then((_) {
        if (identical(_route, route)) {
          _route = null;
          _sessionId = null;
        }
      }),
    );
  }

  /// Closes the view that is showing, if any.
  static void dismiss() {
    final route = _route;
    _route = null;
    _sessionId = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }
}

/// How long the bar stays after the last touch.
const Duration kCastBarStay = Duration(seconds: 4);

/// A cast that is being received, as the whole screen: the picture and nothing else. A touch
/// brings up a small bar with where the picture comes from and the way to stop it; it goes away
/// by itself. When the sender allows it the picture can be operated, with the touch gestures of a
/// remote session; otherwise a finger can still zoom and move the picture.
///
/// Going back asks whether to stop receiving: the cast does not go on out of sight, where the
/// sender would take it for being watched. The screen stays on while the picture is there.
class CastViewPage extends StatefulWidget {
  const CastViewPage({super.key, required this.incoming, this.barStays = kCastBarStay});

  final IncomingCast incoming;

  /// How long the bar stays after the last touch; tests make it short.
  final Duration barStays;

  @override
  State<CastViewPage> createState() => _CastViewPageState();
}

class _CastViewPageState extends State<CastViewPage> {
  late final SessionLive _live = SessionLive(widget.incoming.session);
  late final RemoteViewController _view = RemoteViewController();
  late final TouchEngine _engine;
  Timer? _hide;
  bool _barShown = true;
  bool _barWasShownAtDown = true;
  final Map<int, Offset> _downs = {};
  bool _dragged = false;

  /// The first picture is on its way to the screen; until then the page says it waits.
  bool _pictureShown = false;

  IncomingCast get _incoming => widget.incoming;

  /// The picture can be operated: the sender allows it and the session does not hold it back.
  bool get _canOperate => _incoming.controlAllowed && !_live.viewOnly.value;

  @override
  void initState() {
    super.initState();
    _engine = TouchEngine(
      view: _view,
      sink: SessionMouseSink(_incoming.session),
      mode: TouchMode.direct,
    )..viewOnly = !_canOperate;
    _live.viewOnly.addListener(_onViewOnly);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(ScreenAwake.hold());
    _restartTimer();
    unawaited(
      _incoming.firstFrame.then((shown) {
        if (mounted && shown) setState(() => _pictureShown = true);
      }),
    );
  }

  @override
  void dispose() {
    _hide?.cancel();
    _live.viewOnly.removeListener(_onViewOnly);
    _engine.dispose();
    _live.dispose();
    _view.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(ScreenAwake.release());
    super.dispose();
  }

  void _onViewOnly() => _engine.viewOnly = !_canOperate;

  void _restartTimer() {
    _hide?.cancel();
    _hide = Timer(widget.barStays, () {
      if (mounted) setState(() => _barShown = false);
    });
  }

  void _showBar() {
    _restartTimer();
    if (!_barShown) setState(() => _barShown = true);
  }

  void _onDown(PointerDownEvent e) {
    if (_downs.isEmpty) {
      _barWasShownAtDown = _barShown;
      _dragged = false;
    }
    _downs[e.pointer] = e.position;
    _showBar();
  }

  void _onMove(PointerMoveEvent e) {
    final start = _downs[e.pointer];
    if (start != null && (e.position - start).distance > kTouchSlop) _dragged = true;
    _showBar();
  }

  void _onUp(PointerUpEvent e) {
    _downs.remove(e.pointer);
    // Where the picture cannot be operated a tap on a bar that is up puts it away again.
    if (_downs.isEmpty && !_dragged && _barWasShownAtDown && !_canOperate) {
      _hide?.cancel();
      setState(() => _barShown = false);
    }
  }

  Future<void> _stop() async {
    try {
      await _incoming.stop();
    } on Object {
      // The cast was over already.
    }
    if (!mounted) return;
    // Taken out of the way of the back button, which would ask again.
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
  }

  /// Back asks first; the answer "stop" ends the cast and leaves, "keep watching" stays.
  Future<void> _askToStop() async {
    _showBar();
    final stop = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final l = dialog.l10n;
        final t = dialog.kd;
        return KdDialog(
          title: l.castViewerStopTitle,
          icon: Icons.stop_circle_outlined,
          tone: KdTone.warning,
          maxWidth: 420,
          actions: [
            TextButton(
              key: const ValueKey('cast-viewer-stop-confirm'),
              style: TextButton.styleFrom(
                foregroundColor: t.danger,
                minimumSize: const Size(0, kdMinTouchTarget),
              ),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(l.castViewerStopConfirm),
            ),
            FilledButton(
              key: const ValueKey('cast-viewer-keep'),
              autofocus: true,
              style: FilledButton.styleFrom(minimumSize: const Size(0, kdMinTouchTarget)),
              onPressed: () => Navigator.of(dialog).pop(false),
              child: Text(l.castViewerKeepWatching),
            ),
          ],
          child: Text(
            l.castViewerStopBody,
            style: Theme.of(dialog).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        );
      },
    );
    if (stop ?? false) await _stop();
  }

  void _leave() => unawaited(Navigator.of(context).maybePop());

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ListenableBuilder(
      listenable: _live.state,
      builder: (context, child) => PopScope(
        // Once the cast is over there is nothing to ask about.
        canPop: _live.state.value.isClosed,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_askToStop());
        },
        child: child!,
      ),
      child: Scaffold(
        key: const ValueKey('cast-view-page'),
        backgroundColor: t.videoBackdrop,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onDown,
              onPointerMove: _onMove,
              onPointerUp: _onUp,
              onPointerCancel: (e) => _downs.remove(e.pointer),
              child: RemoteSurface(
                session: _incoming.session,
                live: _live,
                view: _view,
                engine: _engine,
                showRemoteCursor: _canOperate,
              ),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([_live.displays, _live.frames, _live.state]),
              builder: (context, _) => _Status(
                live: _live,
                pictureShown: _pictureShown,
                onLeave: _leave,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.all(KdTokens.s12),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: IgnorePointer(
                        ignoring: !_barShown,
                        child: AnimatedSlide(
                          duration: KdTokens.medium,
                          curve: KdTokens.curve,
                          offset: _barShown ? Offset.zero : const Offset(0, -1.4),
                          child: AnimatedOpacity(
                            duration: KdTokens.medium,
                            opacity: _barShown ? 1 : 0,
                            child: CastViewerBar(
                              name: _incoming.fromName,
                              source: _incoming.sourceName,
                              canOperate: _canOperate,
                              onStop: () => unawaited(_stop()),
                              onInteract: _showBar,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What lies over the picture while there is none, or after the cast ended.
class _Status extends StatelessWidget {
  const _Status({required this.live, required this.pictureShown, required this.onLeave});

  final SessionLive live;
  final bool pictureShown;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final closed = live.state.value.isClosed;
    if (!closed && pictureShown) return const SizedBox.shrink();
    // The picture is dark in either theme, so what is said over it is in the dark theme's
    // colours, and not hard to read in the light one.
    return Theme(
      data: mobileTheme(KdTheme.dark()),
      child: Builder(
        builder: (context) {
          final t = context.kd;
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(KdTokens.s24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (closed)
                    Icon(Icons.cast_rounded, size: 32, color: t.textTertiary)
                  else
                    const SizedBox.square(
                      dimension: 28,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                  const SizedBox(height: KdTokens.s16),
                  Text(
                    closed ? l.castViewerEnded : l.castViewerWaiting,
                    textAlign: TextAlign.center,
                    style: text.titleMedium!.copyWith(color: t.textSecondary),
                  ),
                  if (closed) ...[
                    const SizedBox(height: KdTokens.s16),
                    OutlinedButton(onPressed: onLeave, child: Text(l.actionClose)),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The small bar over a received cast: where it comes from, whether it can be operated, and the
/// button to stop receiving.
class CastViewerBar extends StatelessWidget {
  const CastViewerBar({
    super.key,
    required this.name,
    required this.source,
    required this.canOperate,
    required this.onStop,
    this.onInteract,
  });

  final String name;
  final String source;
  final bool canOperate;
  final VoidCallback onStop;

  /// A button of the bar was touched: the bar stays up.
  final VoidCallback? onInteract;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$name, $source, ${canOperate ? l.castViewerCanControl : l.castViewerViewOnly}',
      child: Material(
        key: const ValueKey('cast-viewer-bar'),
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
                  color: canOperate ? t.warningSoft : t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(
                  canOperate ? Icons.touch_app_rounded : Icons.cast_connected_rounded,
                  size: 20,
                  color: canOperate ? t.warning : t.accent,
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall!.copyWith(color: t.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            source,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s8),
                        Flexible(child: _ModeChip(canOperate: canOperate)),
                      ],
                    ),
                  ],
                ),
              ),
              Semantics(
                button: true,
                label: l.castStopReceiving,
                excludeSemantics: true,
                child: TextButton.icon(
                  key: const ValueKey('cast-viewer-stop'),
                  style: TextButton.styleFrom(
                    foregroundColor: t.danger,
                    minimumSize: const Size(0, kdMinTouchTarget),
                    padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                  ),
                  onPressed: onStop,
                  icon: const Icon(Icons.stop_circle_outlined, size: 20),
                  label: Text(l.castStopShort),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Whether the picture can be operated, as a small label that stands out when it can.
class _ModeChip extends StatelessWidget {
  const _ModeChip({required this.canOperate});

  final bool canOperate;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Container(
      key: const ValueKey('cast-viewer-mode'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: canOperate ? t.warningSoft : t.surfaceSunken,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        canOperate ? l.castViewerCanControlShort : l.castViewerViewOnly,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(
          color: canOperate ? t.warning : t.textTertiary,
        ),
      ),
    );
  }
}
