import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Monospace style for fingerprints and codes.
TextStyle fingerprintStyle(BuildContext context) => Theme.of(context).textTheme.bodyLarge!.copyWith(
  fontFamily: 'Menlo',
  fontFamilyFallback: const ['SF Mono', 'Consolas', 'Cascadia Mono', 'Courier New', 'monospace'],
  fontFeatures: KdTheme.tabularFigures,
  fontSize: 14.5,
  letterSpacing: 0.4,
  height: 1.5,
  color: context.kd.textPrimary,
);

/// A fingerprint laid out in rows of four groups so that it is easy to read
/// aloud and compare.
class FingerprintBlock extends StatelessWidget {
  const FingerprintBlock({super.key, required this.fingerprint, this.trailing});

  final String fingerprint;

  /// Shown at the end of the block (for example a copy button).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final groups = fingerprint.split(RegExp(r'\s+')).where((g) => g.isNotEmpty).toList();
    final rows = <List<String>>[
      for (var i = 0; i < groups.length; i += 4)
        groups.sublist(i, i + 4 > groups.length ? groups.length : i + 4),
    ];
    final style = fingerprintStyle(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s8, KdTokens.s12),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Semantics(
              label: fingerprint,
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final row in rows)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < row.length; i++) ...[
                          if (i > 0) const SizedBox(width: KdTokens.s16),
                          Text(row[i], style: style),
                        ],
                      ],
                    ),
                ],
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
