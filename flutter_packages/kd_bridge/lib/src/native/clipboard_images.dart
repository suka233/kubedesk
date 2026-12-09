import 'dart:async';

import 'package:flutter/services.dart';

/// PNG images from the Android, iOS and Linux system clipboard.
///
/// Use Flutter's [Clipboard] for text. Read images from the foreground in
/// response to an app or user action. The operating system may prompt on reads.
abstract final class SystemClipboardImages {
  static const _channel = MethodChannel('com.usekube.kubedesk/clipboard_images');

  static final StreamController<void> _changes = StreamController<void>.broadcast(
    onListen: () => _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changes.add(null);
    }),
    onCancel: () => _channel.setMethodCallHandler(null),
  );

  /// Changes to the active GTK selection on Linux.
  static Stream<void> get changes => _changes.stream;

  /// Reads the first available image as PNG, or null when there is no image.
  static Future<Uint8List?> readPng() => _channel.invokeMethod<Uint8List>('readPng');

  /// Replaces the clipboard with a PNG image.
  static Future<void> writePng(Uint8List bytes) => _channel.invokeMethod<void>('writePng', bytes);
}
