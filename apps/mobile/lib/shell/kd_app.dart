import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../brand.dart';
import '../features/nearby/cast_sending_bar.dart';
import '../l10n/l10n.dart';
import 'mobile_theme.dart';
import 'settings_controller.dart';

/// Wraps [home] in a [MaterialApp] configured with the KubeDesk theme and the
/// language and theme chosen in the settings.
class KdApp extends StatefulWidget {
  const KdApp({super.key, required this.home, this.navigatorKey, this.casts});

  final Widget home;
  final GlobalKey<NavigatorState>? navigatorKey;

  /// The casting interface of the client. With it a bar stays on top of every page while this
  /// phone casts; without it (where there is no client) the app has no such bar.
  final CastApi? casts;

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
  State<KdApp> createState() => _KdAppState();
}

class _KdAppState extends State<KdApp> {
  late final GlobalKey<NavigatorState> _ownNavigator = GlobalKey<NavigatorState>();

  GlobalKey<NavigatorState> get _navigatorKey => widget.navigatorKey ?? _ownNavigator;

  @override
  Widget build(BuildContext context) {
    final settings = SettingsController.instance;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = settings.value;
        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: Brand.productName,
          debugShowCheckedModeBanner: false,
          theme: mobileTheme(KdTheme.light()),
          darkTheme: mobileTheme(KdTheme.dark()),
          themeMode: KdApp.themeModeFor(s.theme),
          locale: KdApp.localeFor(s.language),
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
            // English for every other language, and where the system names none.
            return const Locale('en');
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
              child: CastScope(
                casts: widget.casts,
                navigatorKey: _navigatorKey,
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: widget.home,
        );
      },
    );
  }
}
