import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Toolbar icon that opens a popover. A disabled one is greyed and inert.
class ToolbarMenuButton extends StatelessWidget {
  const ToolbarMenuButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.children,
    required this.onOpenChanged,
    this.enabled = true,
    this.active = false,
    this.tone = KdTone.neutral,
    this.badge,
    this.controller,
  });

  final IconData icon;
  final String tooltip;
  final List<Widget> children;
  final ValueChanged<bool> onOpenChanged;
  final bool enabled;

  /// Highlights the icon although the popover is closed (a feature is on).
  final bool active;
  final KdTone tone;
  final Widget? badge;

  /// To open or close the popover from outside.
  final MenuController? controller;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    controller: controller,
    onOpen: () => onOpenChanged(true),
    onClose: () => onOpenChanged(false),
    menuChildren: children,
    builder: (context, controller, _) => KdIconButton(
      icon: icon,
      tooltip: tooltip,
      selected: enabled && (controller.isOpen || active),
      tone: tone,
      badge: badge,
      onPressed: enabled ? () => controller.isOpen ? controller.close() : controller.open() : null,
    ),
  );
}
