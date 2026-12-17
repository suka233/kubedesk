import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import 'cast_texts.dart';

/// A cast that could not start, told in the middle of a sheet: an icon in the tone of the
/// problem, what it is, and what to do about it.
class CastErrorView extends StatelessWidget {
  const CastErrorView({super.key, required this.info});

  final CastErrorInfo info;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(color: info.tone.background(t), shape: BoxShape.circle),
            child: Icon(info.icon, size: 28, color: info.tone.foreground(t)),
          ),
          const SizedBox(height: KdTokens.s16),
          Text(
            info.title,
            textAlign: TextAlign.center,
            style: text.titleLarge!.copyWith(color: t.textPrimary),
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            info.body,
            textAlign: TextAlign.center,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ],
      ),
    );
  }
}
