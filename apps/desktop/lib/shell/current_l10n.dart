import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../l10n/l10n.dart';
import 'kd_app.dart';
import 'settings_controller.dart';

/// The texts in the language the person chose (the system's where they chose
/// none), for what is said outside any widget: a notification, a menu of the
/// tray, the name of a shortcut.
AppLocalizations currentL10n({LanguageSetting? language}) {
  final locale =
      KdApp.localeFor(language ?? SettingsController.instance.value.language) ??
      ui.PlatformDispatcher.instance.locale;
  return lookupAppLocalizations(Locale(locale.languageCode == 'zh' ? 'zh' : 'en'));
}
