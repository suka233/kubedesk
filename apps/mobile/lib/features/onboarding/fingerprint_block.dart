import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../home/home_styles.dart';

/// A fingerprint laid out in rows of groups so that it is easy to read aloud
/// and compare. Rows hold four groups when they fit and fewer on narrow
/// screens or with large text.
class FingerprintBlock extends StatelessWidget {
  const FingerprintBlock({super.key, required this.fingerprint, this.trailing});

  final String fingerprint;

  /// Shown at the end of the block (for example a copy button).
  final Widget? trailing;

  static const double _fontSize = 14;
  static const double _gap = 14;

  /// Splits on spaces and hyphens, the two ways fingerprints are grouped.
  static List<String> groupsOf(String fingerprint) =>
      fingerprint.split(RegExp(r'[\s-]+')).where((g) => g.isNotEmpty).toList();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final groups = groupsOf(fingerprint);
    final style = monoStyle(context, size: _fontSize, letterSpacing: 0.4, weight: FontWeight.w500);
    final longest = groups.fold<String>('', (m, g) => g.length > m.length ? g : m);
    final groupWidth = (TextPainter(
      text: TextSpan(text: longest, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout()).width;
    return Container(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s8, KdTokens.s4, KdTokens.s8),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                var perRow = 4;
                while (perRow > 1 &&
                    perRow * groupWidth + (perRow - 1) * _gap > constraints.maxWidth) {
                  perRow ~/= 2;
                }
                final rows = <List<String>>[
                  for (var i = 0; i < groups.length; i += perRow)
                    groups.sublist(i, math.min(i + perRow, groups.length)),
                ];
                return Semantics(
                  label: fingerprint,
                  excludeSemantics: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final row in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < row.length; i++) ...[
                                if (i > 0) const SizedBox(width: _gap),
                                Text(row[i], style: style),
                              ],
                            ],
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
