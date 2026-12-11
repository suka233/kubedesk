import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import 'brand_mark.dart';
import 'mac_permission_guide.dart';

/// Shown instead of the permission steps while the app runs from a disk image
/// or a quarantined copy: macOS ties a permission to where the app lives, so
/// the app has to be in Applications first.
class PermissionInstallCard extends StatelessWidget {
  const PermissionInstallCard({
    super.key,
    required this.location,
    required this.canCopy,
    required this.busy,
    required this.onCopy,
    this.forAgent = false,
  });

  final PermissionGuideLocation location;

  /// Whether the app can copy itself to Applications; otherwise Finder is needed.
  final bool canCopy;
  final bool busy;
  final VoidCallback onCopy;

  /// Whether this is asked for the background agent, which lives inside the app and moves with it.
  final bool forAgent;

  /// Below this width the picture goes above the text.
  static const double _wideBreakpoint = 440;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final product = Brand.productName;
    final body = canCopy
        ? l.permissionGuideInstallBody
        : location == PermissionGuideLocation.translocated
        ? l.permissionGuideInstallTranslocatedBody(product)
        : l.permissionGuideInstallFinderBody(product);
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(l.permissionGuideInstallTitle(product), style: text.titleMedium),
        ),
        const SizedBox(height: 4),
        Text(body, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        if (forAgent) ...[
          const SizedBox(height: 4),
          Text(
            l.permissionGuideInstallAgentNote(product),
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ],
        if (canCopy) ...[
          const SizedBox(height: KdTokens.s12),
          FilledButton.icon(
            onPressed: busy ? null : onCopy,
            icon: const Icon(Icons.drive_file_move_outlined, size: 16),
            label: Text(l.permissionGuideInstallAction),
          ),
        ],
      ],
    );
    return Container(
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.accent.withValues(alpha: 0.28)),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= _wideBreakpoint) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const _InstallArt(),
                const SizedBox(width: KdTokens.s20),
                Expanded(child: details),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _InstallArt(),
              const SizedBox(height: KdTokens.s12),
              details,
            ],
          );
        },
      ),
    );
  }
}

/// The app, three arrows that light up in turn, and the Applications folder.
class _InstallArt extends StatefulWidget {
  const _InstallArt();

  @override
  State<_InstallArt> createState() => _InstallArtState();
}

class _InstallArtState extends State<_InstallArt> with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock
        ..stop()
        ..value = 0.5;
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  /// How lit the [index]th arrow is: a wave that runs from the app to the folder.
  double _glow(int index) {
    final wave = math.sin((_clock.value - index / 6) * 2 * math.pi);
    return 0.25 + 0.75 * math.pow(math.max(0, wave), 2);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _clock,
        builder: (context, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(size: 44),
            const SizedBox(width: KdTokens.s4),
            for (var i = 0; i < 3; i++)
              Opacity(
                opacity: _glow(i),
                child: Icon(Icons.chevron_right_rounded, size: 20, color: t.accent),
              ),
            const SizedBox(width: KdTokens.s4),
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                border: Border.all(color: t.outline),
              ),
              child: Icon(Icons.folder_rounded, size: 26, color: t.accent),
            ),
          ],
        ),
      ),
    );
  }
}
