import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../brand.dart';
import '../l10n/l10n.dart';
import 'settings_controller.dart';

/// Wraps [home] in a [MaterialApp] configured with the KubeDesk theme and the
/// language/theme from the settings. Every window (view) builds its own.
class KdApp extends StatelessWidget {
  const KdApp({super.key, required this.home, this.debugShowBanner = false});

  final Widget home;
  final bool debugShowBanner;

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
          title: Brand.productName,
          debugShowCheckedModeBanner: debugShowBanner,
          theme: KdTheme.light(),
          darkTheme: KdTheme.dark(),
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
          home: home,
        );
      },
    );
  }
}
