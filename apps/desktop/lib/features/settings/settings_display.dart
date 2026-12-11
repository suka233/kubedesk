import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_widgets.dart';

/// How new sessions look and behave on this computer: default scaling, the
/// remote cursor, mouse buttons and display tabs. Only sessions opened afterwards use
/// these; a session can still be changed on the fly without touching them.
List<Widget> displayPreferenceTiles(
  BuildContext context,
  AppSettings s,
  void Function(AppSettings Function(AppSettings s) change) update,
) {
  final l = context.l10n;
  return [
    SettingTile(
      title: l.settingsDisplayScale,
      hint: l.settingsDisplayScaleHint,
      child: SettingsSegmented<DisplayScale>(
        key: const ValueKey('settings-display-scale'),
        label: l.settingsDisplayScale,
        value: s.defaultScale,
        onChanged: (v) => update((s) => s.copyWith(defaultScale: v)),
        options: [
          KdSegment(DisplayScale.fit, l.settingsDisplayScaleFit),
          KdSegment(DisplayScale.original, l.settingsDisplayScaleOriginal),
          KdSegment(DisplayScale.stretch, l.settingsDisplayScaleStretch),
        ],
      ),
    ),
    SettingTile(
      title: l.settingsDisplayCursor,
      hint: l.settingsDisplayCursorHint,
      child: Switch(
        key: const ValueKey('settings-display-cursor'),
        value: s.showRemoteCursor,
        onChanged: (v) => update((s) => s.copyWith(showRemoteCursor: v)),
      ),
    ),
    SettingTile(
      title: l.settingsDisplaySwapButtons,
      hint: l.settingsDisplaySwapButtonsHint,
      child: Switch(
        key: const ValueKey('settings-display-swap-buttons'),
        value: s.swapMouseButtons,
        onChanged: (v) => update((s) => s.copyWith(swapMouseButtons: v)),
      ),
    ),
    SettingTile(
      title: l.settingsOpenDisplayTabs,
      child: Semantics(
        label: l.settingsOpenDisplayTabs,
        child: Switch(
          key: const ValueKey('settings-open-display-tabs'),
          value: s.openDisplayTabs,
          onChanged: (v) => update((s) => s.copyWith(openDisplayTabs: v)),
        ),
      ),
    ),
  ];
}
