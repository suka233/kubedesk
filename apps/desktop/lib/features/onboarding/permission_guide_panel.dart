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
/// slot stays empty here. The native side also clips the panel to
/// [cornerRadius]; the picture here fills the whole rectangle and draws its
/// outline along the same curve.
class PermissionGuidePanel extends StatefulWidget {
  const PermissionGuidePanel({super.key, required this.update});

  final PermissionGuideUpdate update;

  /// Size of the native panel, in logical pixels. Keep it equal to the one in
  /// `PermissionGuidePanel.swift`.
  static const Size size = Size(304, 224);

  /// Radius of the corners of the native panel, in logical pixels.
  static const double cornerRadius = 14;

  /// Side of the small icon in the strip under the switch picture.
  static const double stripIconSize = 28;

  @override
  State<PermissionGuidePanel> createState() => _PermissionGuidePanelState();
}

class _PermissionGuidePanelState extends State<PermissionGuidePanel> {
  final _dragSlot = GlobalKey();
  final _stripSlot = GlobalKey();
  Rect? _reportedRect;
  String? _reportedLabel;
  bool _reportedLayout = false;

  /// Whether the explanation of the permission takes the place of the steps.
  bool _why = false;

  @override
  void didUpdateWidget(PermissionGuidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.update;
    final now = widget.update;
    // A step that moved on, or another permission, is a new page; a repeated event is not.
    if (before.phase != now.phase ||
        before.resume.permission != now.resume.permission ||
        before.resume.page != now.resume.page) {
      _why = false;
    }
  }

  String get _product =>
      widget.update.resume.page.isAgent ? '${Brand.productName} Agent' : Brand.productName;

  void _reportLayout() {
    if (!mounted) return;
    final key = _why
        ? null
        : switch (widget.update.phase) {
            PermissionGuidePhase.dragIntoList => _dragSlot,
            PermissionGuidePhase.enableToggle => _stripSlot,
            _ => null,
          };
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    final rect = box == null || !box.attached ? null : box.localToGlobal(Offset.zero) & box.size;
    final l = context.l10n;
    final label = rect == null ? null : l.permissionGuidePanelDragLabel(_product);
    if (_reportedLayout && _reportedRect == rect && _reportedLabel == label) return;
    _reportedLayout = true;
    _reportedRect = rect;
    _reportedLabel = label;
    unawaited(
      MacPermissionGuide.instance.setDragRect(
        View.of(context).viewId,
        rect,
        label: label,
        help: rect == null ? null : l.permissionGuidePanelDragHelp,
      ),
    );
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
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PermissionGuidePanel.cornerRadius),
              side: BorderSide(color: t.outline),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, 14, KdTokens.s16, 14),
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
    final product = _product;
    final name = switch (permission) {
      SystemPermission.screenRecording => l.permissionGuideScreenTitle,
      SystemPermission.accessibility => l.permissionGuideAccessibilityTitle,
    };
    final explainable =
        update.phase == PermissionGuidePhase.dragIntoList ||
        update.phase == PermissionGuidePhase.enableToggle;
    final eyebrow = _Eyebrow(
      permission: permission,
      name: name,
      action: explainable
          ? _WhyButton(open: _why, onPressed: () => setState(() => _why = !_why))
          : null,
    );
    if (explainable && _why) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          eyebrow,
          const SizedBox(height: KdTokens.s8),
          Expanded(
            child: _Why(
              key: const ValueKey('why'),
              permission: permission,
              forAgent: update.resume.page.isAgent,
            ),
          ),
        ],
      );
    }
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
          const SizedBox(height: KdTokens.s8),
          _Title(l.permissionGuidePanelDragTitle(product)),
          Expanded(
            child: Center(
              child: PermissionGuideStage(
                key: const ValueKey('drag-stage'),
                mode: PermissionGuideStageMode.drag,
                iconSlot: Semantics(
                  label: l.permissionGuidePanelDragLabel(product),
                  child: SizedBox.square(key: _dragSlot, dimension: PermissionGuideStage.iconSize),
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: context.kd.outline)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  l.permissionGuidePanelDragHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _hintStyle(context),
                ),
              ),
            ),
          ),
        ],
      ),
      PermissionGuidePhase.enableToggle => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          eyebrow,
          const SizedBox(height: KdTokens.s8),
          _Title(l.permissionGuidePanelToggleTitle(product)),
          Expanded(
            child: Center(
              child: PermissionGuideStage(
                key: const ValueKey('toggle-stage'),
                mode: PermissionGuideStageMode.toggle,
                label: product,
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: context.kd.outline)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Semantics(
                    label: l.permissionGuidePanelDragLabel(product),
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

/// The permission being set up, above the title, and the way to ask why it is needed.
class _Eyebrow extends StatelessWidget {
  const _Eyebrow({required this.permission, required this.name, this.action});

  final SystemPermission permission;
  final String name;
  final Widget? action;

  /// Tall enough for [_WhyButton], so that the rows below do not move when it comes and goes.
  static const double height = 22;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox(
      height: height,
      child: Row(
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
          if (action case final action?)
            // A long label gives way to the name rather than pushing it out of the panel.
            ConstrainedBox(constraints: const BoxConstraints(maxWidth: 148), child: action),
        ],
      ),
    );
  }
}

/// Opens and closes the explanation of the permission.
class _WhyButton extends StatelessWidget {
  const _WhyButton({required this.open, required this.onPressed});

  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    // One node for the button, so that the state is announced with it.
    return MergeSemantics(
      child: Semantics(
        expanded: open,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: t.accent,
            minimumSize: const Size(0, _Eyebrow.height),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            // The panel stays where it is, so the button must not ask for more room than it uses.
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            textStyle: Theme.of(context).textTheme.labelMedium,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KdTokens.rSmall)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!open) ...[
                const Icon(Icons.help_outline_rounded, size: 13),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  open ? l.permissionGuidePanelWhyClose : l.permissionGuidePanelWhy,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the permission is for and what does not work without it; for the background
/// agent also why it asks again. The same words as the permission page.
class _Why extends StatelessWidget {
  const _Why({super.key, required this.permission, required this.forAgent});

  final SystemPermission permission;
  final bool forAgent;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(height: 1.35);
    final (what, off) = switch (permission) {
      SystemPermission.screenRecording => (
        l.permissionGuideScreenBody,
        l.permissionGuideScreenOff,
      ),
      SystemPermission.accessibility => (
        l.permissionGuideAccessibilityBody,
        l.permissionGuideAccessibilityOff,
      ),
    };
    // Anything beyond the panel can be reached by scrolling rather than being cut off. A screen
    // reader reads all of it, as one piece, when it appears.
    return SingleChildScrollView(
      child: MergeSemantics(
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(what, style: style.copyWith(color: t.textPrimary)),
              const SizedBox(height: 6),
              _Note(icon: Icons.info_outline_rounded, text: off, style: style),
              if (forAgent)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: t.outline)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      l.permissionGuidePanelAgentWhy,
                      style: style.copyWith(color: t.textSecondary),
                    ),
                  ),
                )
              else
                _Note(
                  icon: Icons.lock_outline_rounded,
                  text: l.permissionGuideReassure,
                  style: style,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small line with a glyph in front, for what is lost without a permission and for reassurance.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text, required this.style});

  final IconData icon;
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 12, color: t.textTertiary),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(text, style: style.copyWith(color: t.textSecondary)),
          ),
        ],
      ),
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
