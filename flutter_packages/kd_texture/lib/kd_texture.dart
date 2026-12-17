import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

/// Engine setup, video textures and operating system integration.
/// Video frames stay in native memory.
abstract final class KdTexture {
  static const _channel = MethodChannel('kubedesk/texture');

  static final _cursorPixels = Expando<Future<ByteData?>>();
  static int _cursorRequest = 0;

  static final _pencilHover = StreamController<KdPencilHover>.broadcast(
    onListen: () => _channel.setMethodCallHandler(_handlePlatformEvent),
    onCancel: () => _channel.setMethodCallHandler(null),
  );

  static Future<void> _handlePlatformEvent(MethodCall call) async {
    if (call.method != 'pencilHover') return;
    final data = call.arguments as Map<Object?, Object?>;
    _pencilHover.add(
      KdPencilHover(
        ui.Offset((data['x'] as num).toDouble(), (data['y'] as num).toDouble()),
        left: data['left'] == true,
        tilt: (data['tilt'] as num?)?.toDouble(),
        orientation: (data['orientation'] as num?)?.toDouble(),
      ),
    );
  }

  /// Apple Pencil hover in Flutter view coordinates, on devices that report it.
  static Stream<KdPencilHover> get pencilHover => _pencilHover.stream;

  /// Requests the display's playback refresh rate and controls idle sleep.
  /// Returns the platform's preferred refresh rate, if it could determine one.
  static Future<double?> mobilePresentation({
    required bool lowLatency,
    required bool keepAwake,
  }) async {
    try {
      final rate = await _channel.invokeMethod<num>('mobilePresentation', {
        'lowLatency': lowLatency,
        'keepAwake': keepAwake,
      });
      return rate?.toDouble();
    } on MissingPluginException {
      return null;
    }
  }

  /// Sets a native macOS or Windows cursor. The [hotspot] is in image pixels
  /// and [imageScale] is the number of source pixels per logical point.
  static Future<void> setCursor({
    required ui.Image image,
    required ui.Offset hotspot,
    double imageScale = 1.0,
  }) async {
    final request = ++_cursorRequest;
    final width = image.width;
    final height = image.height;
    final bytes = await (_cursorPixels[image] ??= image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ));
    if (request != _cursorRequest) return;
    if (bytes == null) throw StateError('Could not read cursor pixels');
    await _channel.invokeMethod<void>('setCursor', {
      'rgba': bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      ),
      'width': width,
      'height': height,
      'hotspotX': hotspot.dx.round(),
      'hotspotY': hotspot.dy.round(),
      'imageScale': imageScale,
    });
  }

  /// Clears the native override and restores the system pointer.
  static Future<void> restoreCursor() {
    ++_cursorRequest;
    return _channel.invokeMethod<void>('restoreCursor');
  }

  /// Loads the bundled Rust library and starts the platform-thread SDK pump.
  static Future<String> initialize() async => (await _channel.invokeMethod<String>('initialize'))!;

  /// Writable application support directory on mobile.
  static Future<String> dataDirectory() async =>
      (await _channel.invokeMethod<String>('dataDirectory'))!;

  /// Queries current screen recording and accessibility grants.
  static Future<Map<String, bool>> permissions() async => Map<String, bool>.from(
    (await _channel.invokeMapMethod<String, bool>('permissions'))!,
  );

  /// Opens the corresponding system preferences panel.
  static Future<void> openSettings(String permission) =>
      _channel.invokeMethod<void>('openSettings', permission);

  /// Stops the Android projection foreground service and its hosted sessions.
  static Future<void> stopProjection() => _channel.invokeMethod<void>('stopProjection');

  /// Requests the Android microphone permission from the active activity.
  static Future<bool> requestMicrophone() async =>
      (await _channel.invokeMethod<bool>('requestMicrophone')) ?? false;

  /// Native registration and raster-consumption counters, without pixels.
  static Future<Map<String, Object?>> diagnostics() async => Map<String, Object?>.from(
    (await _channel.invokeMapMethod<String, Object?>('diagnostics'))!,
  );
}

/// An Apple Pencil hover sample in logical viewport coordinates.
class KdPencilHover {
  const KdPencilHover(this.position, {required this.left, this.tilt, this.orientation});

  final ui.Offset position;
  final bool left;
  final double? tilt;
  final double? orientation;
}
