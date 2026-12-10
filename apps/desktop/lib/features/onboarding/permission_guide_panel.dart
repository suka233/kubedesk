import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import 'mac_permission_guide.dart';
import 'permission_guide_stage.dart';

/// Content of the small panel that sits beside System Settings while a
/// permission is being turned on.
///
/// The app icon itself is drawn and dragged by the native side over the empty
/// slot that this widget reports with [MacPermissionGuide.setDragRect], so the
/// slot stays empty here.
class PermissionGuidePanel extends StatefulWidget {
  const PermissionGuidePanel({super.key, required this.update});

  final PermissionGuideUpdate update;

  /// Size of the native panel, in logical pixels.
  static const Size size = Size(304, 180);

  /// Side of the small icon in the strip under the switch picture.
  static const double stripIconSize = 28;

  @override
  State<PermissionGuidePanel> createState() => _PermissionGuidePanelState();
}

class _PermissionGuidePanelState extends State<PermissionGuidePanel> {
  final _dragSlot = GlobalKey();
  final _stripSlot = GlobalKey();
  Rect? _reportedRect;
  bool _reportedLayout = false;

  void _reportLayout() {
    if (!mounted) return;
    final key = switch (widget.update.phase) {
      PermissionGuidePhase.dragIntoList => _dragSlot,
      PermissionGuidePhase.enableToggle => _stripSlot,
      _ => null,
    };
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    final rect = box == null || !box.attached ? null : box.localToGlobal(Offset.zero) & box.size;
    if (_reportedLayout && _reportedRect == rect) return;
    _reportedLayout = true;
    _reportedRect = rect;
    unawaited(MacPermissionGuide.instance.setDragRect(View.of(context).viewId, rect));
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportLayout());
    final t = context.kd;
    return MediaQuery.withNoTextScaling(
      // The native panel has a fixed size, so the text cannot grow with the system setting.
      child: Material(
        color: t.surfaceRaised,
        child: DecoratedBox(
          decoration: BoxDecoration(border: Border.all(color: t.outline)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              14,
              KdTokens.s16,
              14,
            ),
            child: _content(context),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final l = context.l10n;
    final update = widget.update;
    final permission = update.resume.permission;
    final product = update.resume.page.isAgent ? '${Brand.productName} Agent' : Brand.productName;
    final name = switch (permission) {
      SystemPermission.screenRecording => l.permissionGuideScreenTitle,
      SystemPermission.accessibility => l.permissionGuideAccessibilityTitle,
    };
    final eyebrow = _Eyebrow(permission: permission, name: name);
    return switch (update.phase) {
      PermissionGuidePhase.waitingForSettings => _Message(
        eyebrow: eyebrow,
        leading: const _Spinner(),
        title: l.permissionGuidePanelWaiting,
      ),
      PermissionGuidePhase.dragIntoList => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          eyebrow,
          const SizedBox(height: 6),
          _Title(l.permissionGuidePanelDragTitle(product)),
          const SizedBox(height: 10),
          PermissionGuideStage(
            key: const ValueKey('drag-stage'),
            mode: PermissionGuideStageMode.drag,
            iconSlot: Semantics(
              label: product,
              child: SizedBox.square(key: _dragSlot, dimension: PermissionGuideStage.iconSize),
            ),
          ),
          const Spacer(),
          Text(
            l.permissionGuidePanelDragHint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _hintStyle(context),
          ),
        ],
      ),
      PermissionGuidePhase.enableToggle => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          eyebrow,
          const SizedBox(height: 6),
          _Title(l.permissionGuidePanelToggleTitle(product)),
          const SizedBox(height: 10),
          PermissionGuideStage(
            key: const ValueKey('toggle-stage'),
            mode: PermissionGuideStageMode.toggle,
            label: product,
          ),
          const Spacer(),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: context.kd.outline)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Semantics(
                    label: product,
                    child: SizedBox.square(
                      key: _stripSlot,
                      dimension: PermissionGuidePanel.stripIconSize,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Text(
                      l.permissionGuidePanelToggleHint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _hintStyle(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      PermissionGuidePhase.granted => _Granted(
        key: const ValueKey('granted'),
        title: l.permissionGuidePanelGrantedTitle(name),
        body: update.status?.needsRestart(permission) ?? false
            ? l.permissionGuidePanelGrantedRestart(product)
            : null,
      ),
      PermissionGuidePhase.needsRestart => _Message(
        eyebrow: eyebrow,
        leading: const _Badge(icon: Icons.restart_alt_rounded, tone: KdTone.warning),
        title: l.permissionGuidePanelRestartTitle,
        body: l.permissionGuidePanelRestartBody(product),
      ),
      PermissionGuidePhase.installRequired => _Message(
        eyebrow: eyebrow,
        leading: const _Badge(icon: Icons.drive_file_move_outlined, tone: KdTone.accent),
        title: l.permissionGuidePanelInstallTitle,
        body: _canCopy(update)
            ? l.permissionGuidePanelInstallBody(product)
            : l.permissionGuidePanelInstallFinderBody,
      ),
      // The native side closes the panel in the other phases.
      _ => const SizedBox.shrink(),
    };
  }

  static bool _canCopy(PermissionGuideUpdate update) =>
      update.location == PermissionGuideLocation.mountedVolume &&
      (update.status?.canInstall ?? update.canInstall);

  static TextStyle _hintStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.textSecondary);
}

/// The permission being set up, above the title.
class _Eyebrow extends StatelessWidget {
  const _Eyebrow({required this.permission, required this.name});

  final SystemPermission permission;
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      children: [
        Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: t.accentSoft,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Icon(
            permission == SystemPermission.screenRecording
                ? Icons.desktop_windows_outlined
                : Icons.accessibility_new_rounded,
            size: 12,
            color: t.accent,
          ),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}

/// One line that names what to do. A long product name shrinks instead of wrapping.
class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: SizedBox(
        width: double.infinity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            text,
            maxLines: 1,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ),
    );
  }
}

/// A picture on the left, a title and a few words on the right.
class _Message extends StatelessWidget {
  const _Message({required this.eyebrow, required this.leading, required this.title, this.body});

  final Widget eyebrow;
  final Widget leading;
  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        eyebrow,
        Expanded(
          child: Row(
            children: [
              leading,
              const SizedBox(width: KdTokens.s16),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium,
                      ),
                      if (body != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          body!,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(color: t.textSecondary),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.tone});

  final IconData icon;
  final KdTone tone;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
      ),
      child: Icon(icon, size: 24, color: tone.foreground(t)),
    );
  }
}

/// Opening System Settings usually takes a moment; with reduced motion it stands still.
class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox.square(
      dimension: 44,
      child: Center(
        child: MediaQuery.disableAnimationsOf(context)
            ? Icon(Icons.more_horiz_rounded, size: 24, color: t.accent)
            : SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: t.accent),
              ),
      ),
    );
  }
}

/// The permission is on: a check mark that pops in once.
class _Granted extends StatelessWidget {
  const _Granted({super.key, required this.title, this.body});

  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: still ? Duration.zero : const Duration(milliseconds: 520),
            builder: (context, value, _) {
              final pop = Curves.easeOutBack.transform(value.clamp(0.0, 1.0));
              final ring = Curves.easeOut.transform(value);
              return SizedBox.square(
                dimension: 64,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Opacity(
                      opacity: (1 - ring).clamp(0.0, 1.0) * 0.5,
                      child: Container(
                        width: 44 + 20 * ring,
                        height: 44 + 20 * ring,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: t.success, width: 2),
                        ),
                      ),
                    ),
                    Transform.scale(
                      scale: pop,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: t.successSoft, shape: BoxShape.circle),
                        child: Icon(Icons.check_rounded, size: 28, color: t.success),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 4),
          Semantics(
            liveRegion: true,
            child: Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleMedium,
            ),
          ),
          if (body != null) ...[
            const SizedBox(height: 2),
            Text(
              body!,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: t.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}
