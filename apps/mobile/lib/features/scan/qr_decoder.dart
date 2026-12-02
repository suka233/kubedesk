import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// One grey-scale camera frame: [bytes] holds [height] rows of [stride] bytes,
/// the first [width] bytes of each row are pixels.
class LumaFrame {
  const LumaFrame({
    required this.bytes,
    required this.stride,
    required this.width,
    required this.height,
  });

  /// Luminance from a 32-bit BGRA frame (the fallback format of some cameras).
  /// [stride] is the byte length of one input row.
  factory LumaFrame.fromBgra(
    Uint8List bgra, {
    required int stride,
    required int width,
    required int height,
  }) {
    final out = Uint8List(width * height);
    for (var y = 0; y < height; y++) {
      var src = y * stride;
      final dst = y * width;
      for (var x = 0; x < width; x++, src += 4) {
        // Integer approximation of 0.299 R + 0.587 G + 0.114 B.
        out[dst + x] = (bgra[src + 2] * 77 + bgra[src + 1] * 150 + bgra[src] * 29) >> 8;
      }
    }
    return LumaFrame(bytes: out, stride: width, width: width, height: height);
  }

  final Uint8List bytes;
  final int stride;
  final int width;
  final int height;
}

/// Reads one QR code from [frame] and returns its text, or null when the frame
/// shows none. Tries the picture as it is and inverted (light modules on a dark
/// ground), each with a local and a global threshold.
String? decodeQr(LumaFrame frame) {
  if (frame.width <= 0 || frame.height <= 0 || frame.stride < frame.width) return null;
  // The last row of a camera buffer may be shorter than the stride.
  final rows = math.min(frame.height, (frame.bytes.length - frame.width) ~/ frame.stride + 1);
  if (rows <= 0) return null;
  final LuminanceSource plain = _StridedLuminance(frame, rows);
  final hints = DecodeHints()
    ..put(DecodeHintType.possibleFormats, [BarcodeFormat.qrCode])
    ..put(DecodeHintType.tryHarder);
  final reader = QRCodeReader();
  for (final source in [plain, plain.invert()]) {
    for (final local in [true, false]) {
      final binarizer = local ? HybridBinarizer(source) : GlobalHistogramBinarizer(source);
      try {
        return reader.decode(BinaryBitmap(binarizer), hints: hints).text;
      } on ReaderException {
        continue;
      } on RangeError {
        // A damaged frame can make the detector index outside the picture.
        continue;
      }
    }
  }
  return null;
}

/// Luminance of a frame whose rows are [LumaFrame.stride] bytes apart.
class _StridedLuminance extends LuminanceSource {
  _StridedLuminance(this._frame, int rows) : super(_frame.width, rows);

  final LumaFrame _frame;

  @override
  Int8List getRow(int y, Int8List? row) {
    final out = (row == null || row.length < width) ? Int8List(width) : row;
    final start = _frame.bytes.offsetInBytes + y * _frame.stride;
    out.setRange(0, width, _frame.bytes.buffer.asInt8List(start, width));
    return out;
  }

  @override
  Int8List getMatrix() {
    final out = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      final start = _frame.bytes.offsetInBytes + y * _frame.stride;
      out.setRange(y * width, (y + 1) * width, _frame.bytes.buffer.asInt8List(start, width));
    }
    return out;
  }
}

/// [decodeQr] on a short-lived isolate, so that the user interface thread never
/// waits for the detector. The pixels are handed over without a second copy.
Future<String?> decodeQrInBackground(LumaFrame frame) {
  final data = TransferableTypedData.fromList([frame.bytes]);
  final stride = frame.stride;
  final width = frame.width;
  final height = frame.height;
  return Isolate.run(
    () => decodeQr(
      LumaFrame(
        bytes: data.materialize().asUint8List(),
        stride: stride,
        width: width,
        height: height,
      ),
    ),
  );
}

/// Drops a code that was already reported within [window].
class CodeDeduper {
  CodeDeduper({this.window = const Duration(seconds: 2), DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Duration window;
  final DateTime Function() _now;
  String? _last;
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// True when [text] should be reported; remembers it.
  bool accept(String text) {
    final now = _now();
    if (text == _last && now.difference(_lastAt) < window) return false;
    _last = text;
    _lastAt = now;
    return true;
  }
}
