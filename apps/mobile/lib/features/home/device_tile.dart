import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Rounded icon tile of a device with a small presence dot in its corner.
/// [online] null means the presence is unknown, and no dot is drawn.
class DeviceTile extends StatelessWidget {
  const DeviceTile({super.key, required this.icon, required this.online, this.ring, this.fill});

  final IconData icon;
  final bool? online;

  /// Colour of the ring around the dot: the surface the tile sits on.
  final Color? ring;

  /// Background of the tile of an offline device; defaults to a sunken tone.
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ExcludeSemantics(
      child: SizedBox(
        width: 44,
        height: 44,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: online == false ? (fill ?? t.surfaceSunken) : t.accentSoft,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Icon(icon, size: 20, color: online == false ? t.textTertiary : t.accent),
            ),
            if (online != null)
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: ring ?? t.surface),
                  alignment: Alignment.center,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: online! ? t.success : t.textTertiary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
