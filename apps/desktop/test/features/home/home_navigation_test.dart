import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';

void main() {
  setUp(HomeNavigation.reset);
  tearDown(HomeNavigation.reset);

  group('the way back from the settings', () {
    test('opened the plain way from the home page, it leads home', () {
      HomeNavigation.openSettings();
      expect(HomeNavigation.route.value, HomeRoute.settings);
      expect(HomeNavigation.settingsTarget.value, isNull);

      HomeNavigation.closeSettings();
      expect(HomeNavigation.route.value, HomeRoute.home);
    });

    test('opened from Nearby, it leads back to Nearby', () {
      HomeNavigation.openNearby();
      HomeNavigation.openSettings();
      HomeNavigation.closeSettings();
      expect(HomeNavigation.route.value, HomeRoute.nearby);
    });

    test('asking again while the settings are open does not make them their own way back', () {
      HomeNavigation.openNearby();
      HomeNavigation.openSettings();
      HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
      HomeNavigation.closeSettings();
      expect(HomeNavigation.route.value, HomeRoute.nearby);
    });

    test('every opening decides the way back anew', () {
      HomeNavigation.openNearby();
      HomeNavigation.openSettings();
      HomeNavigation.closeSettings();
      HomeNavigation.openHome();
      HomeNavigation.openSettings();
      HomeNavigation.closeSettings();
      expect(HomeNavigation.route.value, HomeRoute.home);
    });
  });

  group('the setting to open at', () {
    test('is what the caller asked for, and nothing when it asked for none', () {
      HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
      expect(HomeNavigation.settingsTarget.value, SettingsItem.remoteVirtualDisplays);

      HomeNavigation.openSettings();
      expect(HomeNavigation.settingsTarget.value, isNull);
    });

    test('a plain opening can stand in for the callback of a button', () {
      void Function() onPressed = HomeNavigation.openSettings;
      onPressed();
      expect(HomeNavigation.route.value, HomeRoute.settings);
    });
  });
}
