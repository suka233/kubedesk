import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Monospace style with tabular figures for IDs, codes and fingerprints.
TextStyle monoStyle(
  BuildContext context, {
  double size = 14,
  FontWeight weight = FontWeight.w500,
  Color? color,
  double letterSpacing = 0.3,
}) => TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: const ['SF Mono', 'Roboto Mono', 'Cascadia Mono', 'Courier New', 'monospace'],
  fontFeatures: KdTheme.tabularFigures,
  fontSize: size,
  fontWeight: weight,
  letterSpacing: letterSpacing,
  color: color ?? context.kd.textPrimary,
);
