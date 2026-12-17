import 'package:flutter/foundation.dart';

/// Which page the home tab shows.
enum HomeRoute { home, settings, nearby }

/// Process-wide navigation state of the home tab, so that dialogs raised
/// elsewhere (for example the connection error dialog) can ask for the
/// settings page.
abstract final class HomeNavigation {
  static final ValueNotifier<HomeRoute> route = ValueNotifier(HomeRoute.home);

  /// True once the user chose "set up later" during first-run setup. Kept in
  /// memory only: the first-run page comes back on the next start.
  static final ValueNotifier<bool> onboardingSkipped = ValueNotifier(false);

  static void openSettings() => route.value = HomeRoute.settings;
  static void openNearby() => route.value = HomeRoute.nearby;
  static void openHome() => route.value = HomeRoute.home;

  /// Puts the state back to its start-up values (tests).
  @visibleForTesting
  static void reset() {
    route.value = HomeRoute.home;
    onboardingSkipped.value = false;
  }
}
