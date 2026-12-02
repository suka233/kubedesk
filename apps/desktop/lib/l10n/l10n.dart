import 'package:flutter/widgets.dart';

import 'gen/app_localizations.dart';

export 'gen/app_localizations.dart';

extension L10nContext on BuildContext {
  /// Localised strings for the current locale.
  AppLocalizations get l10n => AppLocalizations.of(this);
}
