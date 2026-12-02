import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import 'settings_widgets.dart';
import 'settings_write.dart';

/// Rows for how new sessions show the other screen: default scale, remote
/// cursor and swapped mouse buttons. They are saved at once and only shape
/// sessions opened afterwards.
List<Widget> displayPreferenceRows(BuildContext context, AppSettings s) {
  final l = context.l10n;
  return [
    SettingsBlock(
      title: l.settingsScale,
      hint: l.settingsScaleHint,
      child: SettingsChoice<DisplayScale>(
        key: const ValueKey('settings-scale'),
        semanticLabel: l.settingsScale,
        value: s.defaultScale,
        onChanged: (v) =>
            unawaited(writeSettingsQuietly(context, (s) => s.copyWith(defaultScale: v))),
        options: [
          SettingsChoiceOption(DisplayScale.fit, l.settingsScaleFit),
          SettingsChoiceOption(DisplayScale.original, l.settingsScaleOriginal),
          SettingsChoiceOption(DisplayScale.stretch, l.settingsScaleStretch),
        ],
      ),
    ),
    SettingsSwitchRow(
      switchKey: const ValueKey('settings-show-cursor'),
      title: l.settingsShowCursor,
      subtitle: l.settingsShowCursorHint,
      value: s.showRemoteCursor,
      onChanged: (v) =>
          unawaited(writeSettingsQuietly(context, (s) => s.copyWith(showRemoteCursor: v))),
    ),
    SettingsSwitchRow(
      switchKey: const ValueKey('settings-swap-buttons'),
      title: l.settingsSwapButtons,
      subtitle: l.settingsSwapButtonsHint,
      value: s.swapMouseButtons,
      onChanged: (v) =>
          unawaited(writeSettingsQuietly(context, (s) => s.copyWith(swapMouseButtons: v))),
    ),
  ];
}
