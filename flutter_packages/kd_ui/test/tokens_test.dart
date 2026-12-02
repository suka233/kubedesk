import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  for (final entry in {'light': KdTokens.light, 'dark': KdTokens.dark}.entries) {
    final t = entry.value;
    group('${entry.key} tokens', () {
      test('body text reaches WCAG AA on every surface', () {
        for (final bg in [t.canvas, t.surface, t.surfaceRaised, t.surfaceSunken]) {
          expect(_contrast(t.textPrimary, bg), greaterThanOrEqualTo(7));
          expect(_contrast(t.textSecondary, bg), greaterThanOrEqualTo(4.5));
        }
      });

      test('tertiary text is readable on cards', () {
        expect(_contrast(t.textTertiary, t.surface), greaterThanOrEqualTo(3.5));
      });

      test('accent works as text and as a button fill', () {
        expect(_contrast(t.accent, t.surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(t.onAccent, t.accent), greaterThanOrEqualTo(4.5));
      });

      test('status colours are readable on their soft backgrounds', () {
        expect(_contrast(t.success, t.successSoft), greaterThanOrEqualTo(4.5));
        expect(_contrast(t.warning, t.warningSoft), greaterThanOrEqualTo(4.5));
        expect(_contrast(t.danger, t.dangerSoft), greaterThanOrEqualTo(4.5));
        expect(_contrast(t.accent, t.accentSoft), greaterThanOrEqualTo(4.5));
      });
    });
  }

  test('themes expose the tokens through the extension', () {
    expect(KdTheme.light().extension<KdTokens>(), same(KdTokens.light));
    expect(KdTheme.dark().extension<KdTokens>(), same(KdTokens.dark));
    expect(KdTheme.light().brightness, Brightness.light);
    expect(KdTheme.dark().brightness, Brightness.dark);
  });

  test('tokens interpolate between themes', () {
    final mid = KdTokens.light.lerp(KdTokens.dark, 0.5);
    expect(mid.canvas, Color.lerp(KdTokens.light.canvas, KdTokens.dark.canvas, 0.5));
  });
}
