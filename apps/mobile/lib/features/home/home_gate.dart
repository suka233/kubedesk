import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show secondScreenMetrics;
import 'package:kd_texture/kd_texture.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/routes.dart';
import '../../shell/settings_controller.dart';
import '../host/host_approval_watcher.dart';
import '../host/host_end_watcher.dart';
import '../onboarding/onboarding_page.dart';
import '../session/session_page.dart';
import 'home_page.dart';

/// Root page: the first-run server setup until a server is configured (or the
/// user skips it), then the home page. Whatever is showing, a connection
/// request that waits for an answer ([hostApprovals]) takes the whole screen.
class HomeGate extends StatefulWidget {
  const HomeGate({super.key, this.hostApprovals, this.casts, this.secondScreens});

  final CastApi? casts;
  final SecondScreenApi? secondScreens;

  /// The request waiting for the person holding the phone, null when none is;
  /// not given where this phone cannot be controlled.
  final ValueListenable<IncomingRequest?>? hostApprovals;

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> with WidgetsBindingObserver {
  bool _skipped = false;
  final _castOffer = ValueNotifier<IncomingRequest?>(null);
  StreamSubscription<CastOffer>? _offers;
  StreamSubscription<CastReceiverState>? _receiving;
  Route<void>? _castRoute;
  String? _castId;
  RemoteSession? _castSession;
  StreamSubscription<List<SecondScreenSession>>? _secondScreens;
  SecondScreenSession? _secondScreen;
  Route<void>? _secondScreenRoute;
  Timer? _metrics;
  int _presentationRevision = 0;
  bool _presentationActive = false;
  (String, int, int, double, double)? _reportedScreen;
  final _reportedFps = <String, int>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _secondScreens = widget.secondScreens?.sessions.listen((sessions) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showSecondScreen(sessions.where((screen) => screen.session != null).firstOrNull);
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
    _offers = widget.casts?.offers.listen((offer) {
      _castOffer.value = offer;
      unawaited(
        offer.closed.then((_) {
          if (mounted && identical(_castOffer.value, offer)) _castOffer.value = null;
        }),
      );
    });
    _receiving = widget.casts?.receiverState.listen((state) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showCast(state.current);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  void _showCast(IncomingCast? incoming) {
    if (_castId == incoming?.sessionId) return;
    final navigator = Navigator.of(context);
    final previous = _castRoute;
    _castId = incoming?.sessionId;
    _castRoute = null;
    _castSession = null;
    if (previous?.isActive ?? false) navigator.removeRoute(previous!);
    if (incoming == null || incoming.session.currentState.isClosed) {
      unawaited(_configurePresentation());
      return;
    }
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      settings: const RouteSettings(name: AppRoutes.sessionRouteName),
      builder: (_) => SessionPage(session: incoming.session),
    );
    _castRoute = route;
    _castSession = incoming.session;
    unawaited(
      navigator.push(route).then((_) {
        if (identical(_castRoute, route)) {
          _castRoute = null;
          _castSession = null;
          unawaited(_configurePresentation());
          unawaited(incoming.stop().catchError((Object _) {}));
        }
      }),
    );
    unawaited(_configurePresentation());
  }

  void _showSecondScreen(SecondScreenSession? screen) {
    if (_secondScreen?.id == screen?.id) {
      _secondScreen = screen;
      return;
    }
    final navigator = Navigator.of(context);
    final previous = _secondScreenRoute;
    _secondScreenRoute = null;
    _secondScreen = screen;
    _reportedScreen = null;
    if (previous?.isActive ?? false) navigator.removeRoute(previous!);
    final session = screen?.session;
    if (screen == null || session == null || session.currentState.isClosed) {
      unawaited(_configurePresentation());
      return;
    }
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      settings: const RouteSettings(name: AppRoutes.sessionRouteName),
      builder: (_) => SessionPage(session: session, secondScreen: true),
    );
    _secondScreenRoute = route;
    unawaited(
      navigator.push(route).then((_) {
        if (identical(_secondScreenRoute, route)) {
          _secondScreenRoute = null;
          unawaited(_configurePresentation());
          unawaited(screen.stop().catchError((Object _) {}));
        }
      }),
    );
    unawaited(_configurePresentation());
  }

  @override
  void didChangeMetrics() {
    if (_secondScreenRoute == null && _castRoute == null) return;
    _metrics?.cancel();
    _metrics = Timer(const Duration(milliseconds: 250), () {
      if (mounted) unawaited(_configurePresentation());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) didChangeMetrics();
  }

  Future<void> _configurePresentation() async {
    final revision = ++_presentationRevision;
    final screen = _secondScreenRoute == null ? null : _secondScreen;
    final cast = _castSession;
    final active = screen != null || cast != null;
    if (!active && !_presentationActive) return;
    _presentationActive = active;
    final rate = await KdTexture.mobilePresentation(
      lowLatency: active,
      keepAwake: screen != null,
    ).catchError((Object _) => null);
    if (!mounted || revision != _presentationRevision) return;

    final view = View.maybeOf(context);
    final metrics = secondScreenMetrics(view);
    final hz = rate != null && rate.isFinite && rate > 0 ? rate : metrics?.refreshHz ?? 0;
    final fps = hz > 0 ? hz.clamp(30, 120).round() : 60;
    final sessions = [?screen?.session, ?cast];
    _reportedFps.removeWhere((id, _) => !sessions.any((session) => session.sessionId == id));
    for (final session in sessions) {
      if (!session.currentState.isClosed &&
          session is SessionGameModeAccess &&
          session.gameMode.value.supported &&
          _reportedFps[session.sessionId] != fps) {
        _reportedFps[session.sessionId] = fps;
        unawaited(
          (session as SessionGameModeAccess).updateGameMode(true, fps).catchError((Object _) {
            if (_reportedFps[session.sessionId] == fps) _reportedFps.remove(session.sessionId);
          }),
        );
      }
    }

    // On some Android versions the keyboard temporarily reduces the view height.
    if (screen == null || metrics == null || (view?.viewInsets.bottom ?? 0) > 0) return;
    final mode = (screen.id, metrics.pixelWidth, metrics.pixelHeight, metrics.scale, hz);
    if (_reportedScreen == mode) return;
    _reportedScreen = mode;
    await screen
        .updateScreen(
          screen: CastScreen(
            pixelWidth: metrics.pixelWidth,
            pixelHeight: metrics.pixelHeight,
            scale: metrics.scale,
            refreshHz: hz,
            platform: metrics.platform,
            touch: metrics.touch,
          ),
        )
        .catchError((Object _) {
          if (_reportedScreen == mode) _reportedScreen = null;
        });
  }

  @override
  void dispose() {
    unawaited(_offers?.cancel());
    unawaited(_receiving?.cancel());
    unawaited(_secondScreens?.cancel());
    _metrics?.cancel();
    if (_presentationActive) {
      unawaited(
        KdTexture.mobilePresentation(
          lowLatency: false,
          keepAwake: false,
        ).then<void>((_) {}, onError: (Object _) {}),
      );
    }
    WidgetsBinding.instance.removeObserver(this);
    _castOffer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HostApprovalWatcher(
    requests: widget.hostApprovals,
    child: HostApprovalWatcher(
      requests: _castOffer,
      child: HostEndWatcher(
        child: ListenableBuilder(
          listenable: SettingsController.instance,
          builder: (context, _) {
            final hasServer = SettingsController.instance.value.serverAddress.isNotEmpty;
            // A configured server ends a skip, so clearing the address (a reset)
            // shows the setup again.
            if (hasServer) _skipped = false;
            final needsSetup = !hasServer && !_skipped;
            return AnimatedSwitcher(
              duration: KdTokens.medium,
              switchInCurve: KdTokens.curve,
              child: needsSetup
                  ? OnboardingPage(
                      key: const ValueKey('onboarding'),
                      onSkip: () => setState(() => _skipped = true),
                    )
                  : const HomePage(key: ValueKey('home')),
            );
          },
        ),
      ),
    ),
  );
}
