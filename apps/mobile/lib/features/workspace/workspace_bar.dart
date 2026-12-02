import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'workspace_controller.dart';
import 'workspace_widgets.dart';

/// The slim bar above the window picture: the title of the window being shown
/// (it opens the list of apps and windows), the screenshot, and the way out.
class WorkspaceBar extends StatelessWidget {
  const WorkspaceBar({
    super.key,
    required this.controller,
    required this.onSwitch,
    required this.onScreenshot,
    required this.onLeave,
  });

  /// Space the bar takes at the top of the page: its height and the gaps.
  static const double reserved = 52;

  static const double _height = 44;

  final WorkspaceController controller;
  final VoidCallback onSwitch;
  final VoidCallback onScreenshot;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final target = controller.target;
        final app = target == null ? null : controller.appOf(target.window.appId);
        final title = target == null
            ? l.wsBarPick
            : (target.window.title.trim().isEmpty
                  ? (app?.name ?? l.wsUntitled)
                  : target.window.title);
        return Material(
          color: t.surfaceRaised.withValues(alpha: 0.96),
          elevation: 6,
          shadowColor: Colors.black54,
          shape: StadiumBorder(side: BorderSide(color: t.outline)),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _height),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    label: l.wsBarSwitch(title),
                    excludeSemantics: true,
                    onTap: onSwitch,
                    child: InkWell(
                      key: const ValueKey('ws-bar-switch'),
                      onTap: onSwitch,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          KdTokens.s8,
                          KdTokens.s4,
                          KdTokens.s8,
                          KdTokens.s4,
                        ),
                        child: Row(
                          children: [
                            if (target == null)
                              Icon(Icons.apps_rounded, size: 26, color: t.accent)
                            else
                              WorkspaceAppIcon(
                                name: app?.name ?? title,
                                image: app == null ? null : controller.iconOf(app),
                                size: 28,
                              ),
                            const SizedBox(width: KdTokens.s8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    title,
                                    key: const ValueKey('ws-bar-title'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.labelLarge!.copyWith(color: t.textPrimary),
                                  ),
                                  if (target != null && !target.adjusted)
                                    Text(
                                      l.wsBarOriginal,
                                      key: const ValueKey('ws-bar-original'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.labelSmall!.copyWith(color: t.warning),
                                    ),
                                ],
                              ),
                            ),
                            Icon(Icons.expand_more_rounded, size: 20, color: t.textTertiary),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (controller.supports(WorkspaceCapability.screenshot))
                  _BarButton(
                    key: const ValueKey('ws-bar-shot'),
                    icon: Icons.photo_camera_outlined,
                    tooltip: l.wsBarShot,
                    enabled: target != null,
                    onTap: onScreenshot,
                  ),
                _BarButton(
                  key: const ValueKey('ws-bar-leave'),
                  icon: Icons.close_rounded,
                  tooltip: l.wsBarLeave,
                  onTap: onLeave,
                ),
                const SizedBox(width: KdTokens.s4),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool enabled;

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
            width: kdMinTouchTarget,
            height: kdMinTouchTarget,
            child: Icon(icon, size: 22, color: enabled ? t.textPrimary : t.textTertiary),
          ),
        ),
      ),
    );
  }
}
