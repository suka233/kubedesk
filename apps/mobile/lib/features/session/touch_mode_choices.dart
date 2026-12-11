import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import 'gesture_help.dart';

/// Name of a touch mode, as shown in the toolbar tip, the picker and the settings.
String touchModeTitle(AppLocalizations l, TouchMode mode) => switch (mode) {
  TouchMode.touchpad => l.sessionModeTouchpad,
  TouchMode.direct => l.sessionModeDirect,
};

/// What a touch mode does, in a line or two.
String touchModeHint(AppLocalizations l, TouchMode mode) => switch (mode) {
  TouchMode.touchpad => l.sessionModeTouchpadHint,
  TouchMode.direct => l.sessionModeDirectHint,
};

IconData touchModeIcon(TouchMode mode) => switch (mode) {
  TouchMode.touchpad => Icons.touch_app_outlined,
  TouchMode.direct => Icons.ads_click_rounded,
};

/// The touch modes as radio-style tiles, each with what it does. The
/// same list is used by the picker of a session and by the settings.
class TouchModeChoices extends StatelessWidget {
  const TouchModeChoices({super.key, required this.value, required this.onChanged});

  final TouchMode value;
  final ValueChanged<TouchMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Semantics(
      container: true,
      label: l.sessionPickTouchMode,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final mode in TouchMode.values) ...[
            _ModeTile(
              key: ValueKey('touch-mode-${mode.name}'),
              icon: touchModeIcon(mode),
              title: touchModeTitle(l, mode),
              hint: touchModeHint(l, mode),
              recommended: mode == TouchMode.touchpad,
              selected: mode == value,
              onTap: () => onChanged(mode),
            ),
            if (mode != TouchMode.values.last) const SizedBox(height: KdTokens.s8),
          ],
          const SizedBox(height: KdTokens.s4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('touch-mode-guide'),
              onPressed: () => unawaited(showGestureHelp(context, first: value)),
              icon: const Icon(Icons.help_outline_rounded, size: 18),
              label: Text(l.sessionGuideEntry),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the picker of the touch mode and completes with the chosen one, or
/// null when it was dismissed. With [enterWorkspace] the picker also offers to
/// start the window workspace, which closes it and calls the function.
Future<TouchMode?> pickTouchMode(
  BuildContext context,
  TouchMode current, {
  VoidCallback? enterWorkspace,
}) => showKdSheet<TouchMode>(
  context,
  title: context.l10n.sessionPickTouchMode,
  builder: (context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TouchModeChoices(value: current, onChanged: (m) => Navigator.of(context).pop(m)),
        if (enterWorkspace != null) ...[
          const SizedBox(height: KdTokens.s16),
          KdListGroup(
            children: [
              KdNavRow(
                key: const ValueKey('picker-workspace-entry'),
                icon: Icons.window_rounded,
                title: context.l10n.wsEntryTitle,
                subtitle: context.l10n.wsEntryHint,
                onTap: () {
                  Navigator.of(context).pop();
                  enterWorkspace();
                },
              ),
            ],
          ),
        ],
      ],
    ),
  ),
);

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    required this.selected,
    required this.recommended,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String hint;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(KdTokens.rControl + 2);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      child: Material(
        color: selected ? t.accentSoft : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: selected ? t.accent.withValues(alpha: 0.6) : t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.all(KdTokens.s16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 22,
                      color: selected ? t.accent : t.textTertiary,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(icon, size: 18, color: selected ? t.accent : t.textSecondary),
                            const SizedBox(width: KdTokens.s8),
                            Expanded(
                              child: Text(
                                title,
                                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                        if (recommended) ...[
                          const SizedBox(height: KdTokens.s4),
                          Row(
                            children: [
                              Icon(Icons.thumb_up_alt_outlined, size: 14, color: t.accent),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  l.sessionRecommended,
                                  style: text.labelMedium!.copyWith(color: t.accent),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: KdTokens.s4),
                        Text(hint, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
