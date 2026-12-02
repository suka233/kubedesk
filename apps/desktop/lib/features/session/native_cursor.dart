import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:kd_texture/kd_texture.dart';

/// The operating system pointer, which a session picture can replace with the
/// shape of the other computer's cursor while the user's own pointer is over
/// it.
abstract class NativeCursor {
  /// What the picture talks to. Tests put their own in its place.
  static NativeCursor instance = const TextureNativeCursor();

  /// Whether this platform can show a pointer image at all.
  bool get supported;

  /// Shows [image], with the pointer's hot spot at [hotspot] (image pixels).
  /// [imageScale] is how many image pixels make one logical point.
  Future<void> show({
    required ui.Image image,
    required ui.Offset hotspot,
    required double imageScale,
  });

  /// Gives the system pointer back.
  Future<void> restore();
}

/// The native pointer of macOS and Windows, set through the texture plugin.
class TextureNativeCursor implements NativeCursor {
  const TextureNativeCursor();

  @override
  bool get supported =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows;

  @override
  Future<void> show({
    required ui.Image image,
    required ui.Offset hotspot,
    required double imageScale,
  }) => KdTexture.setCursor(image: image, hotspot: hotspot, imageScale: imageScale);

  @override
  Future<void> restore() => KdTexture.restoreCursor();
}

/// Keeps the system pointer in step with what the session picture wants, and
/// only talks to the platform when that changes. A shape the platform refuses
/// is not offered again; the system pointer stays.
class NativeCursorSync {
  ui.Image? _image;
  ui.Offset _hotspot = ui.Offset.zero;
  double _scale = 1;
  ui.Image? _refused;

  /// Whether the pointer image is currently on its way to, or on, the screen.
  bool get showing => _image != null;

  /// Shows [image]. Does nothing when it is already what is shown.
  void show(ui.Image image, ui.Offset hotspot, double scale) {
    final native = NativeCursor.instance;
    if (!native.supported || identical(image, _refused)) {
      release();
      return;
    }
    if (identical(image, _image) && hotspot == _hotspot && scale == _scale) return;
    _image = image;
    _hotspot = hotspot;
    _scale = scale;
    unawaited(
      native.show(image: image, hotspot: hotspot, imageScale: scale).catchError((Object _) {
        // The platform cannot make this pointer: the system arrow stays.
        if (!identical(_image, image)) return;
        _refused = image;
        _image = null;
        unawaited(native.restore().catchError((Object _) {}));
      }),
    );
  }

  /// Gives the system pointer back, if an image was shown.
  void release() {
    if (_image == null) return;
    _image = null;
    unawaited(NativeCursor.instance.restore().catchError((Object _) {}));
  }
}
