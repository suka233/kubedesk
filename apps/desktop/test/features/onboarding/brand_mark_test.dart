import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark_pixels.dart';

final _boundary = GlobalKey();

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  Offset offset = Offset.zero,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: brightness == Brightness.dark ? KdTheme.dark() : KdTheme.light(),
    home: Scaffold(
      body: RepaintBoundary(
        key: _boundary,
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: EdgeInsets.only(left: offset.dx, top: offset.dy),
            child: child,
          ),
        ),
      ),
    ),
  );
}

/// The pixels of the whole test surface as RGBA, and its width.
Future<(Uint8List, int)> _capture(WidgetTester tester) async {
  late Uint8List bytes;
  late int width;
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    width = image.width;
    bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
  });
  return (bytes, width);
}

void _setView(WidgetTester tester, {required double ratio, Size size = const Size(200, 200)}) {
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = size * ratio;
  addTearDown(tester.view.reset);
}

int _argb(Uint8List bytes, int i) =>
    (bytes[i + 3] << 24) | (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];

/// How far a channel of a gradient pixel may be from the exact value; the
/// engine may dither gradients by a level.
const _tolerance = 3;

int _channel(int argb, int shift) => (argb >> shift) & 0xFF;

/// The plate colour `t` of the way down, as red, green and blue.
List<double> _plateAt(double t) => [
  for (final shift in [16, 8, 0])
    _channel(kBrandPixelPlateTop, shift) +
        (_channel(kBrandPixelPlateBottom, shift) - _channel(kBrandPixelPlateTop, shift)) * t,
];

bool _closeTo(Uint8List bytes, int i, List<double> rgb) {
  for (var c = 0; c < 3; c++) {
    if ((bytes[i + c] - rgb[c]).abs() > _tolerance) return false;
  }
  return bytes[i + 3] == 255;
}

/// Whether the pixel at `i` is a colour on the plate gradient, wherever it is.
bool _onPlate(Uint8List bytes, int i) {
  final span = _channel(kBrandPixelPlateBottom, 8) - _channel(kBrandPixelPlateTop, 8);
  final t = ((bytes[i + 1] - _channel(kBrandPixelPlateTop, 8)) / span).clamp(0.0, 1.0);
  return _closeTo(bytes, i, _plateAt(t)) &&
      (bytes[i + 1] - _channel(kBrandPixelPlateTop, 8)).abs() <= span + _tolerance;
}

bool _isInk(Uint8List bytes, int i) {
  final rgb = _argb(bytes, i) & 0xFFFFFF;
  return bytes[i + 3] == 255 && kBrandPixelColors.values.any((c) => (c & 0xFFFFFF) == rgb);
}

void main() {
  group('pixel grids', () {
    test('are square, ordered from simple to detailed, and use known colours', () {
      var previous = 0;
      for (final grid in kBrandPixelGrids) {
        expect(grid.length, greaterThan(previous));
        previous = grid.length;
        for (final row in grid) {
          expect(row.length, grid.length);
          for (final ch in row.split('')) {
            expect(ch == '.' || kBrandPixelColors.containsKey(ch), isTrue, reason: 'colour $ch');
          }
        }
      }
    });

    test('come in three sizes and the plate fades from the top stop to the bottom stop', () {
      expect([for (final grid in kBrandPixelGrids) grid.length], [16, 24, 26]);
      expect(kBrandPixelPlateTop, 0xFF0A1F3D);
      expect(kBrandPixelPlateBottom, 0xFF145073);
    });
  });

  group('BrandMark', () {
    testWidgets('takes the requested size and keeps itself out of the semantics tree', (
      tester,
    ) async {
      await tester.pumpWidget(_host(const BrandMark(size: 52)));
      expect(tester.getSize(find.byType(BrandMark)), const Size(52, 52));
      expect(
        find.descendant(of: find.byType(BrandMark), matching: find.byType(ExcludeSemantics)),
        findsOneWidget,
      );
    });

    // (size, device pixel ratio, cells per side, device pixels per cell, inset in device pixels)
    // The inset is what is left when whole cells do not fill the mark; the
    // picture sits in the middle of it.
    for (final (size, ratio, cells, cell, inset) in [
      (104.0, 1.0, 26, 4, 0),
      (108.0, 1.0, 26, 4, 2),
      (52.0, 2.0, 26, 4, 0),
      (96.0, 1.0, 24, 4, 0),
      (32.0, 1.0, 16, 2, 0),
    ]) {
      testWidgets(
        'draws the $cells-cell grid at $size px and ratio $ratio as blocks of $cell px, '
        'each in its own colour, with the picture $inset px in',
        (tester) async {
          _setView(tester, ratio: ratio);
          await tester.pumpWidget(_host(BrandMark(size: size)));
          final (bytes, width) = await _capture(tester);
          final grid = kBrandPixelGrids.singleWhere((g) => g.length == cells);
          final side = (size * ratio).round();
          // The plate is rounded; skip the cells that its corners may cut.
          final corner = (side * 0.225).ceil() + 1;
          bool inCorner(int px, int py) =>
              (px < corner || px >= side - corner) && (py < corner || py >= side - corner);
          for (var y = 0; y < cells; y++) {
            for (var x = 0; x < cells; x++) {
              final ch = grid[y][x];
              // Test the middle and two corners of the block, to prove edges are sharp.
              for (final (dx, dy) in [(cell ~/ 2, cell ~/ 2), (0, 0), (cell - 1, cell - 1)]) {
                final px = inset + x * cell + dx;
                final py = inset + y * cell + dy;
                final i = (py * width + px) * 4;
                if (ch != '.') {
                  expect(
                    _argb(bytes, i),
                    kBrandPixelColors[ch]!,
                    reason: 'cell $x,$y pixel $dx,$dy',
                  );
                } else if (!inCorner(px, py)) {
                  expect(
                    _closeTo(bytes, i, _plateAt(py / (side - 1))),
                    isTrue,
                    reason: 'cell $x,$y pixel $dx,$dy is not plate',
                  );
                }
              }
            }
          }
          if (inset > 0) {
            // The strip around the picture is plate, not a blend of anything.
            final i = (side ~/ 2 * width + inset - 1) * 4;
            expect(_closeTo(bytes, i, _plateAt((side ~/ 2) / (side - 1))), isTrue);
          }
        },
      );
    }

    testWidgets('fills the plate with a vertical gradient from the top to the bottom stop', (
      tester,
    ) async {
      _setView(tester, ratio: 1);
      await tester.pumpWidget(_host(const BrandMark(size: 104)));
      final (bytes, width) = await _capture(tester);
      // Rows of the first cell column hold no picture; the middle of the first and last rows are
      // inside the rounded corners.
      expect(_argb(bytes, (0 * width + 52) * 4), kBrandPixelPlateTop);
      expect(_argb(bytes, (103 * width + 52) * 4), kBrandPixelPlateBottom);
      var previousBlue = 0;
      for (var y = 24; y <= 80; y += 8) {
        final i = (y * width + 8) * 4;
        expect(_closeTo(bytes, i, _plateAt(y / 103)), isTrue, reason: 'row $y');
        expect(bytes[i + 2], greaterThanOrEqualTo(previousBlue));
        previousBlue = bytes[i + 2];
      }
    });

    testWidgets('leaves the corners of the plate round', (tester) async {
      _setView(tester, ratio: 1);
      await tester.pumpWidget(_host(const BrandMark(size: 104)));
      final (bytes, width) = await _capture(tester);
      expect(bytes[(0 * width + 0) * 4 + 3], 0);
      expect(bytes[(103 * width + 103) * 4 + 3], 0);
      expect(bytes[(60 * width + 0) * 4 + 3], 255);
    });

    for (final (size, ratio) in [(28.0, 1.0), (28.0, 2.0), (32.0, 3.0), (52.0, 2.0), (56.0, 1.5)]) {
      testWidgets(
        'uses only palette colours at $size px and ratio $ratio, even off the pixel grid',
        (
          tester,
        ) async {
          _setView(tester, ratio: ratio);
          await tester.pumpWidget(_host(BrandMark(size: size), offset: const Offset(10.3, 7.7)));
          final (bytes, width) = await _capture(tester);
          final seen = <int>{};
          final inner = (size * ratio * 0.18).ceil();
          final left = (10.3 * ratio).floor() + inner;
          final top = (7.7 * ratio).floor() + inner;
          final span = (size * ratio).floor() - 2 * inner - 2;
          for (var y = top; y < top + span; y++) {
            for (var x = left; x < left + span; x++) {
              final i = (y * width + x) * 4;
              // Every pixel is a palette colour or a colour of the plate gradient,
              // never a blend of two.
              expect(
                _isInk(bytes, i) || _onPlate(bytes, i),
                isTrue,
                reason: 'pixel $x,$y is blended',
              );
              if (_isInk(bytes, i)) seen.add(_argb(bytes, i));
            }
          }
          // The picture shows the K in several colours and the white pointer.
          expect(seen.length, greaterThanOrEqualTo(4));
          expect(seen, contains(kBrandPixelColors['W']));
        },
      );
    }

    testWidgets('looks the same in the light and the dark theme', (tester) async {
      _setView(tester, ratio: 2);
      await tester.pumpWidget(_host(const BrandMark(size: 56)));
      final (light, _) = await _capture(tester);
      await tester.pumpWidget(_host(const BrandMark(size: 56), brightness: Brightness.dark));
      final (dark, _) = await _capture(tester);
      // Only the page behind the mark changes; compare the mark's own area.
      for (var y = 0; y < 112; y++) {
        for (var x = 0; x < 112; x++) {
          final i = (y * 400 + x) * 4;
          // Pixels the plate does not cover show the page colour; skip them.
          if (light[i + 3] == 255 &&
              dark[i + 3] == 255 &&
              (_isInk(light, i) || _onPlate(light, i))) {
            expect(dark.sublist(i, i + 4), light.sublist(i, i + 4), reason: 'pixel $x,$y');
          }
        }
      }
    });
  });
}
