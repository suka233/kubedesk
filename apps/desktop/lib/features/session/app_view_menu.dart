import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'app_view_text.dart';
import 'match_occupant_line.dart';
import 'session_app_view.dart';

/// What the remote app entry of the display menu does, for the toolbar to run.
class AppViewMenuActions {
  const AppViewMenuActions({
    required this.onPick,
    required this.onTakeOver,
    required this.onShowWindow,
    required this.onEnd,
  });

  /// Opens the list of apps.
  final VoidCallback onPick;

  /// Opens the list of apps in order to take the remote app over.
  final VoidCallback onTakeOver;

  /// Brings the window of the running remote app forward.
  final VoidCallback onShowWindow;

  /// Ends the running remote app.
  final VoidCallback onEnd;
}

/// Why the remote app cannot be opened from this menu now, as a sentence; null
/// while it can, and while somebody else has it (that has a sentence of its own).
/// A session that carries one display at a time cannot: the app needs a screen
/// of its own next to the main one.
String? appViewBlockedText(
  AppLocalizations l,
  SessionAppView appView, {
  required bool multiDisplay,
  String? sharedWhy,
}) {
  if (appView.occupied) return null;
  if (!multiDisplay) return l.sessionMatchUnavailable(l.sessionAppViewNeedMulti);
  if (!appView.state.available) {
    return l.sessionMatchUnavailable(appViewReasonText(l, appView.state.unavailableCode));
  }
  return sharedWhy;
}

/// The rows of the display menu that open one app of the other computer in a
/// window of its own: the entry itself, what it offers while an app is up (its
/// window, ending it) and, where somebody else has the remote app, who, and a
/// row to take it over.
List<Widget> appViewMenuEntries(
  BuildContext context,
  SessionAppView appView,
  AppViewMenuActions actions, {
  required bool multiDisplay,
  required ButtonStyle dimmedStyle,
  String? sharedWhy,
}) {
  final l = context.l10n;
  final t = context.kd;
  final text = Theme.of(context).textTheme;
  final up =
      appView.windowOpen &&
      appView.launch != null &&
      (appView.phase == AppViewPhase.opening || appView.phase == AppViewPhase.active);
  final occupied = appView.occupied;
  final holder = appView.occupant;
  final holderName = holder == null ? null : participantName(l, holder);
  final blocked = appViewBlockedText(
    l,
    appView,
    multiDisplay: multiDisplay,
    sharedWhy: sharedWhy,
  );
  final usable = up || (blocked == null && !occupied);
  final reason = occupied
      ? (holderName == null
            ? l.sessionAppViewOccupiedUnknown
            : l.sessionAppViewOccupiedBy(holderName))
      : blocked ?? '';
  final subtitle = up
      ? l.sessionAppViewInUse(appView.appName ?? '')
      : usable
      ? l.sessionAppViewHint
      : reason;
  final subtitleStyle = text.bodySmall!.copyWith(color: up ? t.accent : t.textTertiary);
  final row = MenuItemButton(
    key: const ValueKey('app-view-entry'),
    leadingIcon: const Icon(Icons.web_asset_rounded),
    style: dimmedStyle,
    onPressed: usable ? (up ? actions.onShowWindow : actions.onPick) : null,
    child: Padding(
      padding: EdgeInsets.symmetric(vertical: occupied ? 5 : 2),
      child: SizedBox(
        width: 264,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l.sessionAppViewTitle,
              style: text.bodyMedium!.copyWith(
                fontWeight: FontWeight.w500,
                color: usable ? t.textPrimary : t.textTertiary,
              ),
            ),
            const SizedBox(height: 2),
            if (!usable && occupied && holder != null && holderName != null)
              MatchOccupantLine(
                key: const ValueKey('app-view-occupant'),
                person: holder,
                name: holderName,
                text: reason,
                style: subtitleStyle,
              )
            else
              Text(
                subtitle,
                key: const ValueKey('app-view-subtitle'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: subtitleStyle,
              ),
          ],
        ),
      ),
    ),
  );
  return [
    Semantics(
      toggled: up,
      child: usable ? row : Tooltip(message: reason, child: row),
    ),
    if (up) ...[
      MenuItemButton(
        key: const ValueKey('app-view-show-window'),
        leadingIcon: const Icon(Icons.open_in_new_rounded),
        onPressed: actions.onShowWindow,
        child: Text(l.sessionAppViewGoToWindow),
      ),
      MenuItemButton(
        key: const ValueKey('app-view-end-entry'),
        leadingIcon: Icon(Icons.power_settings_new_rounded, color: t.danger),
        onPressed: actions.onEnd,
        child: Text(l.sessionAppViewEndEntry, style: TextStyle(color: t.danger)),
      ),
    ],
    if (occupied && !up) _takeOverRow(context, appView, actions, holderName, dimmedStyle),
  ];
}

/// The row that takes the remote app over from the one who has it. It is for
/// whoever operates (or the only person connected); anybody else sees it greyed
/// out and is told to take control first.
Widget _takeOverRow(
  BuildContext context,
  SessionAppView appView,
  AppViewMenuActions actions,
  String? holderName,
  ButtonStyle dimmedStyle,
) {
  final l = context.l10n;
  final t = context.kd;
  final text = Theme.of(context).textTheme;
  final allowed = appView.canTakeOver;
  final subtitle = !allowed
      ? l.sessionMatchTakeOverNeedControl
      : holderName == null
      ? l.sessionAppViewTakeOverHintUnknown
      : l.sessionAppViewTakeOverHint(holderName);
  final row = MenuItemButton(
    key: const ValueKey('app-view-takeover'),
    leadingIcon: Icon(Icons.swap_horiz_rounded, color: allowed ? t.accent : null),
    style: dimmedStyle,
    onPressed: allowed ? actions.onTakeOver : null,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: SizedBox(
        width: 264,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l.sessionAppViewTakeOver,
              style: text.bodyMedium!.copyWith(
                fontWeight: FontWeight.w600,
                color: allowed ? t.accent : t.textTertiary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              key: const ValueKey('app-view-takeover-subtitle'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ],
        ),
      ),
    ),
  );
  return allowed ? row : Tooltip(message: l.sessionMatchTakeOverNeedControl, child: row);
}
