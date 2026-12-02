import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/settings_controller.dart';
import '../host/host_end_watcher.dart';
import '../onboarding/onboarding_page.dart';
import 'home_page.dart';

/// Root page: the first-run server setup until a server is configured (or the
/// user skips it), then the home page.
class HomeGate extends StatefulWidget {
  const HomeGate({super.key});

  @override
  State<HomeGate> createState() => _HomeGateState();
}

class _HomeGateState extends State<HomeGate> {
  bool _skipped = false;

  @override
  Widget build(BuildContext context) => HostEndWatcher(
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
  );
}
