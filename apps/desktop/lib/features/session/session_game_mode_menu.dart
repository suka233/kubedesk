import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_game_mode.dart';
import 'session_pointer_lock.dart';
import 'session_view_state.dart';
import 'toolbar_menu_button.dart';

/// Width of the text and the switch of a row of the game mode menu.
const double _rowWidth = 296;

/// The game mode button of the session toolbar and its menu: the switch with
/// what game mode asks for, the performance overlay, and locking the mouse.
///
/// The button is always there, so that a computer that cannot do game mode says
/// so in the menu instead of leaving the user to look for it.
class GameModeMenuButton extends StatefulWidget {
  const GameModeMenuButton({
    super.key,
    required this.session,
    required this.view,
    required this.canInput,
    required this.viewOnly,
    required this.onOpenChanged,
  });

  final RemoteSession session;
  final SessionViewState view;

  /// The other side allows input, and view only is off: the mouse can be locked
  /// only then.
  final bool canInput;
  final bool viewOnly;
  final ValueChanged<bool> onOpenChanged;

  @override
  State<GameModeMenuButton> createState() => _GameModeMenuButtonState();
}

class _GameModeMenuButtonState extends State<GameModeMenuButton> {
  /// A request to the other computer is on its way.
  bool _busy = false;

  Future<void> _switch(bool enable) async {
    if (_busy) return;
    setState(() => _busy = true);
    await switchGameMode(context, widget.session, enable);
    if (mounted) setState(() => _busy = false);
  }

  /// Greys a row that cannot be used now. The menu theme keeps one colour for
  /// every state, so the disabled one is set here.
  ButtonStyle _dimmed(KdTokens t) => ButtonStyle(
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? t.textTertiary : t.textPrimary,
    ),
    iconColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? t.textTertiary : t.textSecondary,
    ),
  );

  /// A row of a title and a line under it, with a switch at its end. The row
  /// takes the press; the switch only shows the state.
  Widget _switchRow(
    BuildContext context, {
    required String id,
    required IconData icon,
    required String title,
    required String subtitle,
    required Color subtitleColor,
    required bool on,
    required VoidCallback? onPressed,
    bool busy = false,
    String? why,
  }) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final row = MenuItemButton(
      key: ValueKey(id),
      closeOnActivate: false,
      leadingIcon: Icon(icon),
      style: _dimmed(t),
      onPressed: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: SizedBox(
          width: _rowWidth,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: text.bodyMedium!.copyWith(
                        fontWeight: FontWeight.w500,
                        color: onPressed == null && !on && !busy ? t.textTertiary : t.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      key: ValueKey('$id-subtitle'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(
                        color: subtitleColor,
                        fontFeatures: KdTheme.tabularFigures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ExcludeSemantics(
                child: IgnorePointer(
                  child: busy
                      ? SizedBox(
                          width: 52,
                          height: 40,
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                            ),
                          ),
                        )
                      : Switch(value: on, onChanged: onPressed == null ? null : (_) {}),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      toggled: on,
      child: why == null ? row : Tooltip(message: why, child: row),
    );
  }

  Widget _lockRow(BuildContext menuContext) {
    final l = menuContext.l10n;
    final t = menuContext.kd;
    final shortcut = widget.session.pointerLockShortcutLabel;
    final why = !widget.canInput
        ? l.sessionAssistNotAllowed
        : widget.viewOnly
        ? l.gameModeLockMouseViewOnly
        : null;
    final row = MenuItemButton(
      key: const ValueKey('game-mode-lock-row'),
      leadingIcon: const Icon(Icons.gps_fixed_rounded),
      trailingIcon: shortcut.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Text(
                shortcut,
                style: Theme.of(
                  menuContext,
                ).textTheme.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ),
      style: _dimmed(t),
      // The menu is gone by the time this runs: the toast goes on the button's context.
      onPressed: why == null
          ? () => unawaited(lockPointerWithFeedback(context, widget.session))
          : null,
      child: Text(l.gameModeLockMouse),
    );
    return why == null ? row : Tooltip(message: why, child: row);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sessionGameMode(widget.session), widget.view]),
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final game = widget.session.gameMode.value;
      final usable = game.supported;
      final canLock = widget.session.canLockPointer;
      final (subtitle, subtitleColor) = game.enabled
          ? (gameModeTargetText(l, game), t.accent)
          : game.supported
          ? (l.gameModeHint, t.textTertiary)
          : (l.gameModeUnsupported, t.textTertiary);
      return ToolbarMenuButton(
        key: const ValueKey('game-mode-menu'),
        icon: game.enabled ? Icons.sports_esports_rounded : Icons.sports_esports_outlined,
        tooltip: game.enabled
            ? '${l.gameModeTitle}\n${gameModeTargetText(l, game)}'
            : l.gameModeTitle,
        active: game.enabled,
        badge: game.enabled
            ? const KdStatusDot(key: ValueKey('game-mode-on-dot'), tone: KdTone.accent, size: 6)
            : null,
        onOpenChanged: widget.onOpenChanged,
        children: [
          _switchRow(
            context,
            id: 'game-mode-switch',
            icon: game.enabled ? Icons.sports_esports_rounded : Icons.sports_esports_outlined,
            title: l.gameModeTitle,
            subtitle: subtitle,
            subtitleColor: subtitleColor,
            on: game.enabled,
            busy: _busy,
            onPressed: usable ? () => unawaited(_switch(!game.enabled)) : null,
            why: game.supported ? null : l.gameModeUnsupported,
          ),
          if (game.enabled)
            _switchRow(
              context,
              id: 'game-mode-hud',
              icon: Icons.query_stats_rounded,
              title: l.gameModeHudTitle,
              subtitle: l.gameModeHudHint,
              subtitleColor: t.textTertiary,
              on: widget.view.gameHud,
              onPressed: () => widget.view.gameHud = !widget.view.gameHud,
            ),
          if (canLock) ...[const Divider(height: 8), _lockRow(context)],
        ],
      );
    },
  );
}

/// The toolbar button that locks the mouse to the picture. It is there only
/// while game mode is on and the other computer can take relative mouse moves
/// (never on Linux); the shortcut is in its tooltip.
class PointerLockButton extends StatelessWidget {
  const PointerLockButton({
    super.key,
    required this.session,
    required this.canInput,
    required this.viewOnly,
    required this.onActionDone,
  });

  final RemoteSession session;

  /// The other side allows input.
  final bool canInput;
  final bool viewOnly;

  /// Called after the press, to give the keyboard back to the picture.
  final VoidCallback onActionDone;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sessionGameMode(session),
    builder: (context, _) {
      if (!session.canLockPointer) return const SizedBox.shrink();
      final l = context.l10n;
      final shortcut = session.pointerLockShortcutLabel;
      final allowed = canInput && !viewOnly;
      final tooltip = [
        l.gameModeLockMouse,
        if (shortcut.isNotEmpty) l.gameModeLockMouseHint(shortcut),
        if (!canInput) l.sessionAssistNotAllowed else if (viewOnly) l.gameModeLockMouseViewOnly,
      ].join('\n');
      return KdIconButton(
        key: const ValueKey('game-mode-lock'),
        icon: Icons.gps_fixed_rounded,
        tooltip: tooltip,
        onPressed: allowed
            ? () {
                unawaited(lockPointerWithFeedback(context, session));
                onActionDone();
              }
            : null,
      );
    },
  );
}
