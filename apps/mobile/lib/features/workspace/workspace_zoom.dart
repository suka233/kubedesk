import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// How a zoom level reads on the control: `+2`, `−3`, or `0`.
String zoomLevelLabel(int level) => switch (level) {
  > 0 => '+$level',
  < 0 => '−${-level}',
  _ => '0',
};

enum _ZoomMenu { restore }

/// A small capsule at the edge of the window picture for the apps that have
/// zoom shortcuts (terminals, editors): bigger text, smaller text, and the
/// level in between. The level opens a menu with the way back to the original
/// size, once there is something to go back from.
///
/// It holds no state: the level comes from the other computer, which is also
/// what applies the remembered level when the app's window is chosen.
class WorkspaceZoomControl extends StatelessWidget {
  const WorkspaceZoomControl({
    super.key,
    required this.level,
    required this.enabled,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onRestore,
  });

  /// The most steps in either direction that the other computer keeps.
  static const int maxLevel = 8;

  /// Steps taken from the app's own size; positive is bigger.
  final int level;

  /// False without keyboard and mouse permission: the level stays visible, the
  /// buttons do not answer.
  final bool enabled;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onRestore;

  static const double _width = 44;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final label = zoomLevelLabel(level);
    return Material(
      key: const ValueKey('ws-zoom'),
      color: t.surfaceRaised.withValues(alpha: 0.94),
      elevation: 4,
      shadowColor: Colors.black54,
      shape: StadiumBorder(side: BorderSide(color: t.outline)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s2),
        child: SizedBox(
          width: _width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ZoomButton(
                key: const ValueKey('ws-zoom-in'),
                icon: Icons.text_increase_rounded,
                tooltip: l.wsZoomIn,
                enabled: enabled && level < maxLevel,
                onTap: onZoomIn,
              ),
              _LevelCell(label: label, menu: enabled && level != 0, onRestore: onRestore),
              _ZoomButton(
                key: const ValueKey('ws-zoom-out'),
                icon: Icons.text_decrease_rounded,
                tooltip: l.wsZoomOut,
                enabled: enabled && level > -maxLevel,
                onTap: onZoomOut,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: Tooltip(
        message: tooltip,
        child: InkResponse(
          onTap: enabled ? onTap : null,
          radius: 24,
          child: SizedBox(
            width: WorkspaceZoomControl._width,
            height: 40,
            child: Icon(icon, size: 22, color: enabled ? t.textPrimary : t.textTertiary),
          ),
        ),
      ),
    );
  }
}

/// The level. Plain text at 0 and while nothing may be changed; otherwise it
/// opens the menu, which says so with a small arrow.
class _LevelCell extends StatelessWidget {
  const _LevelCell({required this.label, required this.menu, required this.onRestore});

  final String label;
  final bool menu;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final changed = label != '0';
    final text = Text(
      label,
      key: const ValueKey('ws-zoom-label'),
      maxLines: 1,
      style: Theme.of(context).textTheme.labelLarge!.copyWith(
        color: changed ? t.accent : t.textSecondary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final description = l.wsZoomLevel(label);
    if (!menu) {
      return Semantics(
        label: description,
        excludeSemantics: true,
        child: SizedBox(height: 28, child: Center(child: text)),
      );
    }
    return PopupMenuButton<_ZoomMenu>(
      key: const ValueKey('ws-zoom-level'),
      tooltip: description,
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      onSelected: (_) => onRestore(),
      itemBuilder: (context) => [
        PopupMenuItem(
          key: const ValueKey('ws-zoom-restore'),
          value: _ZoomMenu.restore,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.restart_alt_rounded, size: 20, color: t.textSecondary),
              const SizedBox(width: KdTokens.s12),
              Flexible(child: Text(l.wsZoomRestore, maxLines: 2, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      ],
      child: SizedBox(
        width: WorkspaceZoomControl._width,
        height: 28,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              text,
              Icon(Icons.expand_more_rounded, size: 14, color: t.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
