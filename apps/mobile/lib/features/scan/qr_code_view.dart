import 'package:kd_ui/kd_ui.dart';
import 'package:qr/qr.dart';

/// The shared QR tile of the design system, under the name this app uses.
class QrCodeView extends KdQrCode {
  const QrCodeView({super.key, required super.data, super.size, super.semanticsLabel});

  /// Encodes [data] with medium error correction.
  static QrImage encode(String data) => KdQrCode.encode(data);
}
