import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../brand.dart';
import '../l10n/l10n.dart';
import 'mobile_theme.dart';
import 'settings_controller.dart';

/// Wraps [home] in a [MaterialApp] configured with the KubeDesk theme and the
/// language and theme chosen in the settings.
class KdApp extends StatelessWidget {
  const KdApp({super.key, required this.home, this.navigatorKey});

  final Widget home;
  final GlobalKey<NavigatorState>? navigatorKey;

  static Locale? localeFor(LanguageSetting s) => switch (s) {
    LanguageSetting.system => null,
    LanguageSetting.zh => const Locale('zh'),
    LanguageSetting.en => const Locale('en'),
  };

  static ThemeMode themeModeFor(ThemeSetting s) => switch (s) {
    ThemeSetting.system => ThemeMode.system,
    ThemeSetting.light => ThemeMode.light,
    ThemeSetting.dark => ThemeMode.dark,
  };

  @override
  Widget build(BuildContext context) {
    final settings = SettingsController.instance;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = settings.value;
        return MaterialApp(
          navigatorKey: navigatorKey,
          title: Brand.productName,
          debugShowCheckedModeBanner: false,
          theme: mobileTheme(KdTheme.light()),
          darkTheme: mobileTheme(KdTheme.dark()),
          themeMode: themeModeFor(s.theme),
          locale: localeFor(s.language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          localeResolutionCallback: (locale, supported) {
            for (final l in supported) {
              if (l.languageCode == locale?.languageCode) return l;
            }
            return const Locale('zh');
          },
          builder: (context, child) {
            // Status bar icons follow the theme, not the system setting.
            final dark = Theme.of(context).brightness == Brightness.dark;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
                statusBarBrightness: dark ? Brightness.dark : Brightness.light,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarContrastEnforced: false,
                systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: home,
        );
      },
    );
  }
}
