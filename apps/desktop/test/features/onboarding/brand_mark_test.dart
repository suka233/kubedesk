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

    testWidgets('draws every cell of the detailed grid as a block of its own colour', (
      tester,
    ) async {
      _setView(tester, ratio: 1);
      await tester.pumpWidget(_host(const BrandMark(size: 96)));
      final (bytes, width) = await _capture(tester);
      final grid = kBrandPixelGrids.last;
      final cell = 96 ~/ grid.length;
      for (var y = 0; y < grid.length; y++) {
        for (var x = 0; x < grid.length; x++) {
          final ch = grid[y][x];
          final want = ch == '.' ? kBrandPixelPlate : kBrandPixelColors[ch]!;
          // Test the middle and a corner of the block, to prove edges are sharp.
          for (final (dx, dy) in [(cell ~/ 2, cell ~/ 2), (0, 0), (cell - 1, cell - 1)]) {
            final i = ((y * cell + dy) * width + x * cell + dx) * 4;
            final got =
                (bytes[i + 3] << 24) | (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
            // Cells next to the rounded plate corners may be partly outside it.
            final inCorner = (x < 8 || x >= grid.length - 8) && (y < 8 || y >= grid.length - 8);
            if (inCorner) continue;
            expect(got, want, reason: 'cell $x,$y pixel $dx,$dy');
          }
        }
      }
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
          final allowed = {kBrandPixelPlate, ...kBrandPixelColors.values};
          final seen = <int>{};
          final inner = (size * ratio * 0.18).ceil();
          final left = (10.3 * ratio).floor() + inner;
          final top = (7.7 * ratio).floor() + inner;
          final span = (size * ratio).floor() - 2 * inner - 2;
          for (var y = top; y < top + span; y++) {
            for (var x = left; x < left + span; x++) {
              final i = (y * width + x) * 4;
              final got =
                  (bytes[i + 3] << 24) | (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
              expect(allowed, contains(got), reason: 'pixel $x,$y is blended');
              seen.add(got);
            }
          }
          // The picture shows the plate, the screen and the white bricks.
          expect(seen.length, greaterThanOrEqualTo(4));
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
          if (light[i + 3] == 255 && dark[i + 3] == 255 && _isPlateOrInk(light, i)) {
            expect(dark.sublist(i, i + 4), light.sublist(i, i + 4), reason: 'pixel $x,$y');
          }
        }
      }
    });
  });
}

bool _isPlateOrInk(Uint8List bytes, int i) {
  final rgb = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
  return rgb == (kBrandPixelPlate & 0xFFFFFF) ||
      kBrandPixelColors.values.any((c) => (c & 0xFFFFFF) == rgb);
}
