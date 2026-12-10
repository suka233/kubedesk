import 'dart:async';

import 'package:flutter/material.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import 'mac_permission_guide.dart';

/// Content of the nonactivating panel. AppKit draws and drags the file icon.
class PermissionGuidePanel extends StatefulWidget {
  const PermissionGuidePanel({super.key, required this.update});

  final PermissionGuideUpdate update;

  @override
  State<PermissionGuidePanel> createState() => _PermissionGuidePanelState();
}

class _PermissionGuidePanelState extends State<PermissionGuidePanel> {
  final _iconSlot = GlobalKey();
  Rect? _reportedRect;
  bool _reportedLayout = false;

  void _reportLayout() {
    if (!mounted) return;
    final box = _iconSlot.currentContext?.findRenderObject() as RenderBox?;
    final rect = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    if (_reportedLayout && _reportedRect == rect) return;
    _reportedLayout = true;
    _reportedRect = rect;
    unawaited(MacPermissionGuide.instance.setDragRect(View.of(context).viewId, rect));
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportLayout());
    final update = widget.update;
    final product = update.resume.page.isAgent ? '${Brand.productName} Agent' : Brand.productName;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final message = switch (update.phase) {
      PermissionGuidePhase.dragIntoList =>
        zh
            ? '找到 $product 后打开开关。列表中没有时，可拖入图标或点「+」。'
            : 'Turn on $product. If it is missing from the list, drag in the app icon or use +.',
      PermissionGuidePhase.enableToggle =>
        zh
            ? '打开 $product 旁的开关。如果找不到，可拖入图标或点「+」。'
            : 'Turn on the switch next to $product. If it is missing, drag in the icon or use +.',
      PermissionGuidePhase.granted => context.l10n.permissionGuideGranted,
      _ => '',
    };
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (update.phase.showsDragSource) ...[
              Semantics(
                label: product,
                child: SizedBox.square(key: _iconSlot, dimension: 64),
              ),
              const SizedBox(height: 8),
            ],
            Flexible(
              child: SingleChildScrollView(
                child: Semantics(
                  liveRegion: true,
                  child: Text(message, textAlign: TextAlign.center),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String permissionGuideInstallHint(BuildContext context, PermissionGuideLocation location) {
  final zh = Localizations.localeOf(context).languageCode == 'zh';
  return switch (location) {
    PermissionGuideLocation.translocated =>
      zh
          ? '请退出应用，在访达中找到原始 App，将它拖到「应用程序」，再从那里打开。'
          : 'Quit the app. In Finder, drag the original app into Applications, then open it from there.',
    _ =>
      zh
          ? '请将磁盘映像中的 App 拷贝到「应用程序」，然后从「应用程序」打开。'
          : 'Copy the app from the disk image to Applications and open it from there.',
  };
}
