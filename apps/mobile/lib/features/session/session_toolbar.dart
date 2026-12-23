import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import 'scroll_stick.dart';
import 'scroll_stick_controller.dart';
import 'touch_mode_choices.dart';

/// The floating bar at the bottom of the session: touch mode (its button opens
/// the picker), keyboard, special keys, the scroll stick, zoom reset, the phone's
/// clipboard, the other sessions and the options sheet. It can
/// fold into a single round button so that it never hides the picture.
class SessionToolbar extends StatelessWidget {
  const SessionToolbar({
    super.key,
    required this.mode,
    required this.keyboardOpen,
    required this.keysOpen,
    required this.zoomed,
    required this.collapsed,
    required this.moreBadge,
    required this.onPickMode,
    required this.onToggleKeyboard,
    required this.onToggleKeys,
    required this.onResetZoom,
    required this.onMore,
    required this.onCollapsedChanged,
    this.inputEnabled = true,
    this.onOpenWindows,
    this.onSendClipboard,
    this.clipboardReady = true,
    this.clipboardBusy = false,
    this.scrollStick,
    this.scrollStickEnabled = true,
    this.onScrollStickHint,
    this.onSwitchSession,
    this.onPreviousSession,
  });

  final TouchMode mode;
  final bool keyboardOpen;
  final bool keysOpen;
  final bool zoomed;
  final bool collapsed;

  /// Unread chat messages, shown on the options button.
  final int moreBadge;
  final VoidCallback onPickMode;
  final VoidCallback onToggleKeyboard;
  final VoidCallback onToggleKeys;
  final VoidCallback onResetZoom;
  final VoidCallback onMore;
  final ValueChanged<bool> onCollapsedChanged;

  /// False while the other side allows viewing only: the keyboard buttons
  /// are greyed out.
  final bool inputEnabled;

  /// In the window workspace: opens the list of apps and windows. The touch
  /// mode is fixed there, so this takes the place of the mode button.
  final VoidCallback? onOpenWindows;

  /// Sends the phone's clipboard to the other computer. Null where the system
  /// clipboard is not the app's to read (the button is not there).
  final VoidCallback? onSendClipboard;

  /// False while sending cannot work (sync is off, or the other side does not
  /// allow it): the button is dimmed but still tells why when tapped.
  final bool clipboardReady;

  /// The clipboard is on its way; the button shows progress.
  final bool clipboardBusy;

  /// The scroll stick in the middle of the bar; null where there is none (the
  /// button is not there).
  final ScrollStickController? scrollStick;

  /// False where nothing can be scrolled (the phone only watches): the stick is
  /// dimmed and takes no finger.
  final bool scrollStickEnabled;

  /// The stick was only tapped: say how it is used.
  final VoidCallback? onScrollStickHint;

  /// Opens the list of the open sessions. Null where the page has a session of its own (the
  /// button is not there).
  final VoidCallback? onSwitchSession;

  /// Goes to the session before this one, with a long press on the button; also on the
  /// folded bar.
  final VoidCallback? onPreviousSession;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final modeLabel = touchModeTitle(l, mode);
    // The bar keeps the height of a bar of full-size buttons, also when it is shown
    // smaller to fit a narrow phone (and when a button comes or goes and that
    // changes), so that what lies above it does not move.
    return SizedBox(
      height: _kBarHeight,
      child: _bar(context, t, l, modeLabel),
    );
  }

  Widget _bar(BuildContext context, KdTokens t, AppLocalizations l, String modeLabel) {
    return AnimatedSwitcher(
      duration: KdTokens.medium,
      switchInCurve: KdTokens.curve,
      switchOutCurve: KdTokens.curve,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(scale: Tween(begin: 0.9, end: 1.0).animate(animation), child: child),
      ),
      child: collapsed
          ? Align(
              key: const ValueKey('collapsed'),
              alignment: Alignment.centerRight,
              child: _Pill(
                child: _ToolButton(
                  icon: Icons.apps_rounded,
                  tooltip: l.sessionToolbarExpand,
                  onTap: () => onCollapsedChanged(false),
                  onLongPress: onPreviousSession,
                  badge: moreBadge,
                  badgeLabel: moreBadge > 0 ? l.chatUnreadCount(moreBadge) : null,
                ),
              ),
            )
          : Align(
              key: const ValueKey('expanded'),
              alignment: Alignment.center,
              // A narrow phone with every button shows the bar a little smaller
              // rather than cutting it off.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _Pill(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onOpenWindows case final openWindows?)
                        _ToolButton(
                          key: const ValueKey('toolbar-windows'),
                          icon: Icons.window_rounded,
                          tooltip: l.wsToolbarWindows,
                          onTap: openWindows,
                        )
                      else
                        _ToolButton(
                          icon: touchModeIcon(mode),
                          tooltip: l.sessionToolbarMode(modeLabel),
                          onTap: onPickMode,
                        ),
                      _ToolButton(
                        icon: keyboardOpen ? Icons.keyboard_hide_outlined : Icons.keyboard_outlined,
                        tooltip: keyboardOpen
                            ? l.sessionToolbarKeyboardHide
                            : l.sessionToolbarKeyboardShow,
                        selected: keyboardOpen,
                        enabled: inputEnabled,
                        onTap: onToggleKeyboard,
                      ),
                      _ToolButton(
                        icon: Icons.keyboard_command_key_rounded,
                        tooltip: keysOpen ? l.sessionToolbarKeysHide : l.sessionToolbarKeys,
                        selected: keysOpen,
                        enabled: inputEnabled,
                        onTap: onToggleKeys,
                      ),
                      if (scrollStick case final stick?)
                        ScrollStickButton(
                          key: const ValueKey('toolbar-scroll-stick'),
                          controller: stick,
                          enabled: scrollStickEnabled && inputEnabled,
                          onTap: onScrollStickHint ?? () {},
                        ),
                      if (zoomed)
                        _ToolButton(
                          icon: Icons.fit_screen_outlined,
                          tooltip: l.sessionToolbarZoomReset,
                          onTap: onResetZoom,
                        ),
                      if (onSendClipboard case final sendClipboard?)
                        _ToolButton(
                          key: const ValueKey('toolbar-send-clipboard'),
                          icon: Icons.content_paste_go_rounded,
                          tooltip: l.sessionToolbarSendClipboard,
                          onTap: sendClipboard,
                          muted: !clipboardReady,
                          busy: clipboardBusy,
                        ),
                      if (onSwitchSession case final switchSession?)
                        _ToolButton(
                          key: const ValueKey('toolbar-switch'),
                          icon: Icons.swap_horiz_rounded,
                          tooltip: l.switchTooltip,
                          onTap: switchSession,
                          onLongPress: onPreviousSession,
                        ),
                      _ToolButton(
                        icon: Icons.more_horiz_rounded,
                        tooltip: l.sessionToolbarMore,
                        onTap: onMore,
                        badge: moreBadge,
                        badgeLabel: moreBadge > 0 ? l.chatUnreadCount(moreBadge) : null,
                      ),
                      Container(
                        width: 1,
                        height: 24,
                        margin: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
                        color: t.outline,
                      ),
                      _ToolButton(
                        icon: Icons.keyboard_arrow_down_rounded,
                        tooltip: l.sessionToolbarCollapse,
                        onTap: () => onCollapsedChanged(true),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// Height of the bar with its buttons at full size.
const double _kBarHeight = 48 + 2 * KdTokens.s4;

class _Pill extends StatelessWidget {
  const _Pill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Material(
      color: t.surfaceRaised.withValues(alpha: 0.96),
      elevation: 6,
      shadowColor: Colors.black54,
      shape: StadiumBorder(side: BorderSide(color: t.outline)),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(KdTokens.s4), child: child),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.onLongPress,
    this.selected = false,
    this.enabled = true,
    this.badge = 0,
    this.badgeLabel,
    this.muted = false,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  /// Takes the place of the tooltip, which a long press shows otherwise.
  final VoidCallback? onLongPress;
  final bool selected;
  final bool enabled;
  final int badge;

  /// What the badge counts, in words, for screen readers.
  final String? badgeLabel;

  /// Looks switched off, yet takes the tap (to say why it does nothing).
  final bool muted;

  /// Shows progress in place of the icon and takes no taps meanwhile.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final active = enabled && !busy;
    return Semantics(
      button: true,
      selected: selected,
      enabled: active,
      label: badge > 0 && badgeLabel != null ? '$tooltip. $badgeLabel' : tooltip,
      excludeSemantics: true,
      onTap: active ? onTap : null,
      onLongPress: active ? onLongPress : null,
      child: Tooltip(
        message: tooltip,
        triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
        child: InkResponse(
          onTap: active ? onTap : null,
          onLongPress: active ? onLongPress : null,
          radius: 28,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: selected ? t.accentSoft : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (busy)
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: t.accent),
                  )
                else
                  Icon(
                    icon,
                    size: 24,
                    color: !enabled || muted
                        ? t.textTertiary
                        : (selected ? t.accent : t.textPrimary),
                  ),
                if (badge > 0)
                  Positioned(
                    top: 7,
                    right: 7,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: t.danger,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        badge > 9 ? '9+' : '$badge',
                        style: Theme.of(context).textTheme.labelSmall!.copyWith(
                          color: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
                          fontSize: 10,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
