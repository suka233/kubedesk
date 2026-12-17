import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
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
  const HomeGate({super.key, this.hostApprovals, this.casts});

  final CastApi? casts;

  /// The request waiting for the person holding the phone, null when none is;
  /// not given where this phone cannot be controlled.
  final ValueListenable<IncomingRequest?>? hostApprovals;

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> {
  bool _skipped = false;
  final _castOffer = ValueNotifier<IncomingRequest?>(null);
  StreamSubscription<CastOffer>? _offers;
  StreamSubscription<CastReceiverState>? _receiving;
  Route<void>? _castRoute;
  String? _castId;

  @override
  void initState() {
    super.initState();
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
    if (previous?.isActive ?? false) navigator.removeRoute(previous!);
    if (incoming == null || incoming.session.currentState.isClosed) return;
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      settings: const RouteSettings(name: AppRoutes.sessionRouteName),
      builder: (_) => SessionPage(session: incoming.session),
    );
    _castRoute = route;
    unawaited(
      navigator.push(route).then((_) {
        if (identical(_castRoute, route)) {
          _castRoute = null;
          unawaited(incoming.stop().catchError((Object _) {}));
        }
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_offers?.cancel());
    unawaited(_receiving?.cancel());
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
