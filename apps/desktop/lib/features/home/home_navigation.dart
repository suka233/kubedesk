import 'package:flutter/foundation.dart';

/// Which page the home tab shows.
enum HomeRoute { home, settings, nearby }

/// A setting the settings page can be opened at: it scrolls there and marks the row for a
/// moment. A row opts in by wrapping itself in `SettingsAnchor`.
enum SettingsItem {
  /// "Allow controllers and second screens to use virtual displays".
  remoteVirtualDisplays,
}

/// Process-wide navigation state of the home tab, so that dialogs raised
/// elsewhere (for example the connection error dialog) can ask for the
/// settings page.
abstract final class HomeNavigation {
  static final ValueNotifier<HomeRoute> route = ValueNotifier(HomeRoute.home);

  /// The setting the settings page was asked to show, until its row has taken the request.
  static final ValueNotifier<SettingsItem?> settingsTarget = ValueNotifier(null);

  /// True once the user chose "set up later" during first-run setup. Kept in
  /// memory only: the first-run page comes back on the next start.
  static final ValueNotifier<bool> onboardingSkipped = ValueNotifier(false);

  /// The page that opened the settings, which the back arrow returns to.
  static HomeRoute _settingsReturn = HomeRoute.home;

  /// Opens the settings, at [at] when given. Back leads to the page this was called from.
  static void openSettings({SettingsItem? at}) {
    // Asking again while the settings are open must not make them their own way back.
    if (route.value != HomeRoute.settings) _settingsReturn = route.value;
    settingsTarget.value = at;
    route.value = HomeRoute.settings;
  }

  /// Leaves the settings for the page that opened them.
  static void closeSettings() => route.value = _settingsReturn;

  static void openNearby() => route.value = HomeRoute.nearby;
  static void openHome() => route.value = HomeRoute.home;

  /// Puts the state back to its start-up values (tests).
  @visibleForTesting
  static void reset() {
    route.value = HomeRoute.home;
    settingsTarget.value = null;
    onboardingSkipped.value = false;
    _settingsReturn = HomeRoute.home;
  }
}
