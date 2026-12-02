import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// The icon of an app of the other computer; its first letter on a quiet tile
/// while there is no picture (or it cannot be decoded).
class WorkspaceAppIcon extends StatelessWidget {
  const WorkspaceAppIcon({super.key, required this.name, this.image, this.size = 36});

  final String name;
  final ImageProvider? image;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final radius = BorderRadius.circular(size * 0.24);
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.surfaceSunken, borderRadius: radius),
      child: Text(
        name.trim().isEmpty ? '?' : String.fromCharCode(name.trim().runes.first).toUpperCase(),
        style: Theme.of(context).textTheme.titleSmall!.copyWith(
          color: t.textSecondary,
          fontSize: size * 0.42,
        ),
      ),
    );
    final picture = image;
    if (picture == null) return ExcludeSemantics(child: letter);
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: radius,
        child: Image(
          image: picture,
          width: size,
          height: size,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => letter,
        ),
      ),
    );
  }
}
