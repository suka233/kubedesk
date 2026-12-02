import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/settings_controller.dart';
import '../host/host_approval_watcher.dart';
import '../host/host_end_watcher.dart';
import '../onboarding/onboarding_page.dart';
import 'home_page.dart';

/// Root page: the first-run server setup until a server is configured (or the
/// user skips it), then the home page. Whatever is showing, a connection
/// request that waits for an answer ([hostApprovals]) takes the whole screen.
class HomeGate extends StatefulWidget {
  const HomeGate({super.key, this.hostApprovals});

  /// The request waiting for the person holding the phone, null when none is;
  /// not given where this phone cannot be controlled.
  final ValueListenable<IncomingRequest?>? hostApprovals;

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> {
  bool _skipped = false;

  @override
  Widget build(BuildContext context) => HostApprovalWatcher(
    requests: widget.hostApprovals,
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
  );
}
