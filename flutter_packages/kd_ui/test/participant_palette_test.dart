import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';

void main() {
  group('the participant palette', () {
    test('has eight distinct colours per theme, none of them red', () {
      for (final palette in [ParticipantPalette.light, ParticipantPalette.dark]) {
        expect(palette, hasLength(ParticipantPalette.size));
        expect(palette.toSet(), hasLength(ParticipantPalette.size));
        for (final c in palette) {
          // Within 18 degrees of pure red on either side of the colour wheel.
          final hue = HSVColor.fromColor(c).hue;
          expect(hue < 18 || hue > 342, isFalse, reason: '$c');
        }
      }
    });

    test('carries a name that reads at 4.5 : 1 or better on every colour', () {
      for (final fill in [
        ...ParticipantPalette.light,
        ...ParticipantPalette.dark,
        ParticipantPalette.localLight,
        ParticipantPalette.localDark,
      ]) {
        final on = ParticipantPalette.onColor(fill);
        expect(ParticipantPalette.contrast(fill, on), greaterThanOrEqualTo(4.5), reason: '$fill');
      }
    });

    test('puts white on every light fill and near-black on every dark one', () {
      for (final fill in [...ParticipantPalette.light, ParticipantPalette.localLight]) {
        expect(ParticipantPalette.onColor(fill), const Color(0xFFFFFFFF), reason: '$fill');
      }
      for (final fill in [...ParticipantPalette.dark, ParticipantPalette.localDark]) {
        expect(ParticipantPalette.onColor(fill), const Color(0xFF0E1117), reason: '$fill');
      }
    });

    test('wraps colour indexes round after eight, below zero too', () {
      expect(ParticipantPalette.slot(0), 0);
      expect(ParticipantPalette.slot(8), 0);
      expect(ParticipantPalette.slot(11), 3);
      expect(ParticipantPalette.slot(-1), 7);
      expect(
        ParticipantPalette.solid(9, Brightness.light),
        ParticipantPalette.solid(1, Brightness.light),
      );
    });

    test('picks the set by brightness and has a slate of its own for the computer', () {
      expect(ParticipantPalette.solid(2, Brightness.dark), ParticipantPalette.dark[2]);
      expect(ParticipantPalette.local(Brightness.light), ParticipantPalette.localLight);
      expect(ParticipantPalette.local(Brightness.dark), ParticipantPalette.localDark);
      for (final c in [...ParticipantPalette.light, ...ParticipantPalette.dark]) {
        expect(c, isNot(anyOf(ParticipantPalette.localLight, ParticipantPalette.localDark)));
      }
    });
  });
}
