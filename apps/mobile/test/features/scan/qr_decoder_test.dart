import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/scan/qr_code_view.dart';
import 'package:kubedesk_mobile/features/scan/qr_decoder.dart';

/// Renders [text] as a camera-like luma frame: [scale] pixels per module, a
/// four-module quiet zone, rows padded to a stride wider than the picture.
LumaFrame render(
  String text, {
  int scale = 4,
  int turns = 0,
  int dark = 0,
  int light = 255,
  int padding = 13,
  int noise = 0,
  int seed = 7,
}) {
  final image = QrCodeView.encode(text);
  final n = image.moduleCount;
  bool at(int r, int c) {
    var rr = r;
    var cc = c;
    for (var i = 0; i < turns; i++) {
      final nr = cc;
      final nc = n - 1 - rr;
      rr = nr;
      cc = nc;
    }
    return image.isDark(rr, cc);
  }

  final side = (n + 8) * scale;
  final stride = side + padding;
  final bytes = Uint8List(stride * side)..fillRange(0, stride * side, 0x7f);
  final rnd = math.Random(seed);
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final r = y ~/ scale - 4;
      final c = x ~/ scale - 4;
      final isDark = r >= 0 && c >= 0 && r < n && c < n && at(r, c);
      var v = isDark ? dark : light;
      if (noise > 0) v = (v + rnd.nextInt(noise * 2 + 1) - noise).clamp(0, 255);
      bytes[y * stride + x] = v;
    }
  }
  return LumaFrame(bytes: bytes, stride: stride, width: side, height: side);
}

void main() {
  final payload = MockQr.connectPayload(peerId: 'office-pc', password: 'demo123');

  group('decodeQr', () {
    test('reads a code from a buffer whose rows are padded', () {
      expect(decodeQr(render(payload)), payload);
    });

    test('reads a long text', () {
      final long = MockQr.loginPayload(
        serverAddress: 'https://remote-desktop.example.com/path/to/console',
        clientLabel: 'Firefox on Linux with a long description',
      );
      expect(decodeQr(render(long, scale: 3)), long);
    });

    for (final turns in [1, 2, 3]) {
      test('reads a code rotated by ${turns * 90} degrees', () {
        expect(decodeQr(render(payload, turns: turns)), payload);
      });
    }

    test('reads a low-contrast, noisy code', () {
      expect(decodeQr(render(payload, dark: 95, light: 165, noise: 14)), payload);
    });

    test('reads light modules on a dark ground', () {
      expect(decodeQr(render(payload, dark: 255, light: 0)), payload);
    });

    test('returns null for a frame without a code', () {
      final flat = LumaFrame(
        bytes: Uint8List(200 * 200)..fillRange(0, 200 * 200, 120),
        stride: 200,
        width: 200,
        height: 200,
      );
      expect(decodeQr(flat), isNull);
      final rnd = math.Random(3);
      final noise = Uint8List.fromList(List.generate(160 * 120, (_) => rnd.nextInt(256)));
      expect(decodeQr(LumaFrame(bytes: noise, stride: 160, width: 160, height: 120)), isNull);
    });

    test('tolerates a buffer that is shorter than stride times height', () {
      final f = render(payload, padding: 40);
      // Cut the padding off the last row, as some camera drivers do.
      final cut = LumaFrame(
        bytes: Uint8List.sublistView(f.bytes, 0, f.bytes.length - 30),
        stride: f.stride,
        width: f.width,
        height: f.height,
      );
      expect(decodeQr(cut), payload);
    });

    test('ignores empty and inconsistent frames', () {
      expect(decodeQr(LumaFrame(bytes: Uint8List(0), stride: 0, width: 0, height: 0)), isNull);
      expect(decodeQr(LumaFrame(bytes: Uint8List(10), stride: 5, width: 8, height: 2)), isNull);
    });
  });

  test('decodeQrInBackground returns the same text from another isolate', () async {
    expect(await decodeQrInBackground(render(payload)), payload);
    expect(
      await decodeQrInBackground(
        LumaFrame(bytes: Uint8List(64 * 64), stride: 64, width: 64, height: 64),
      ),
      isNull,
    );
  });

  test('LumaFrame.fromBgra converts to luminance', () {
    final bgra = Uint8List.fromList([
      0, 0, 0, 255, // black
      255, 255, 255, 255, // white
      0, 0, 255, 255, // red
      0, 255, 0, 255, // green
    ]);
    final f = LumaFrame.fromBgra(bgra, stride: 8, width: 2, height: 2);
    expect(f.width, 2);
    expect(f.stride, 2);
    expect(f.bytes[0], 0);
    expect(f.bytes[1], greaterThanOrEqualTo(254));
    expect(f.bytes[2], inInclusiveRange(70, 80));
    expect(f.bytes[3], inInclusiveRange(145, 155));
  });

  test('CodeDeduper drops a repeat inside the window only', () {
    var now = DateTime(2026, 1, 1);
    final d = CodeDeduper(window: const Duration(seconds: 2), now: () => now);
    expect(d.accept('a'), isTrue);
    expect(d.accept('a'), isFalse);
    expect(d.accept('b'), isTrue);
    expect(d.accept('a'), isTrue);
    now = now.add(const Duration(seconds: 1));
    expect(d.accept('a'), isFalse);
    now = now.add(const Duration(seconds: 2));
    expect(d.accept('a'), isTrue);
  });
}
