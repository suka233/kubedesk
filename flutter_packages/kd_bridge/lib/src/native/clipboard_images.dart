import 'package:flutter/services.dart';

/// PNG images from the Android and iOS system clipboard.
///
/// Use Flutter's [Clipboard] for text. Read images from the foreground in
/// response to an app or user action. The operating system may prompt on reads.
abstract final class SystemClipboardImages {
  static const _channel = MethodChannel('com.usekube.kubedesk/clipboard_images');

  /// Reads the first available image as PNG, or null when there is no image.
  static Future<Uint8List?> readPng() => _channel.invokeMethod<Uint8List>('readPng');

  /// Replaces the clipboard with a PNG image.
  static Future<void> writePng(Uint8List bytes) => _channel.invokeMethod<void>('writePng', bytes);
}
