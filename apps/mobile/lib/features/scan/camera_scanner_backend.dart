import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'qr_decoder.dart';
import 'scanner_backend.dart';

/// Camera error codes that mean the user (or a policy) refused access.
const _deniedCodes = {
  'CameraAccessDenied',
  'CameraAccessDeniedWithoutPrompt',
  'CameraAccessRestricted',
};

/// Reads QR codes from the back camera with the `camera` plugin.
///
/// Frames arrive as YUV planes; only the luminance plane is used. At most one
/// frame is being decoded at a time and about [framesPerSecond] are tried.
class CameraScannerBackend extends QrScannerBackend {
  CameraScannerBackend({
    this.framesPerSecond = 6,
    Future<List<CameraDescription>> Function()? listCameras,
    Future<String?> Function(LumaFrame frame)? decode,
    Duration Function()? clock,
  }) : _listCameras = listCameras ?? availableCameras,
       _decode = decode ?? decodeQrInBackground,
       _elapsed = clock ?? _stopwatchClock();

  static Duration Function() _stopwatchClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  final int framesPerSecond;
  final Future<List<CameraDescription>> Function() _listCameras;
  final Future<String?> Function(LumaFrame frame) _decode;

  final StreamController<String> _codes = StreamController.broadcast();
  final Duration Function() _elapsed;
  final CodeDeduper _deduper = CodeDeduper();

  CameraController? _controller;
  ScannerStatus _status = ScannerStatus.stopped;
  bool _torchSupported = false;
  bool _torchOn = false;
  bool _decoding = false;
  Duration _lastTried = const Duration(seconds: -1);
  bool _disposed = false;

  // Bumped on every start/stop so that a slow start can tell it was overtaken.
  int _generation = 0;

  @override
  ScannerStatus get status => _status;
  @override
  bool get torchSupported => _torchSupported;
  @override
  bool get torchOn => _torchOn;
  @override
  Stream<String> get codes => _codes.stream;

  void _set(ScannerStatus status) {
    if (_disposed) return;
    _status = status;
    notifyListeners();
  }

  @override
  Future<void> start() async {
    if (_disposed || _status == ScannerStatus.starting || _status == ScannerStatus.ready) return;
    final generation = ++_generation;
    _set(ScannerStatus.starting);
    CameraController? controller;
    try {
      final cameras = await _listCameras();
      if (generation != _generation) return;
      if (cameras.isEmpty) {
        _set(ScannerStatus.noCamera);
        return;
      }
      final camera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      if (generation != _generation) {
        await controller.dispose();
        return;
      }
      _controller = controller;
      _torchSupported = camera.lensDirection == CameraLensDirection.back;
      _torchOn = false;
      await controller.startImageStream(_onImage);
      if (generation != _generation) return;
      _set(ScannerStatus.ready);
    } on CameraException catch (e) {
      await _release(controller);
      if (generation != _generation) return;
      _set(_deniedCodes.contains(e.code) ? ScannerStatus.denied : ScannerStatus.failed);
    } on Object {
      // A missing plugin or a platform error: the camera is not usable.
      await _release(controller);
      if (generation != _generation) return;
      _set(ScannerStatus.failed);
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    final controller = _controller;
    _controller = null;
    _torchOn = false;
    _torchSupported = false;
    if (_status != ScannerStatus.stopped) _set(ScannerStatus.stopped);
    await _release(controller);
  }

  Future<void> _release(CameraController? controller) async {
    if (controller == null) return;
    if (identical(controller, _controller)) _controller = null;
    try {
      if (controller.value.isStreamingImages) await controller.stopImageStream();
    } on Object {
      // Already stopped.
    }
    try {
      await controller.dispose();
    } on Object {
      // Already disposed.
    }
  }

  @override
  Future<void> setTorch({required bool on}) async {
    final controller = _controller;
    if (controller == null || !_torchSupported) return;
    try {
      await controller.setFlashMode(on ? FlashMode.torch : FlashMode.off);
      _torchOn = on;
    } on CameraException {
      _torchSupported = false;
      _torchOn = false;
    }
    if (!_disposed) notifyListeners();
  }

  void _onImage(CameraImage image) {
    // Cheap checks first: most frames are dropped before any conversion.
    if (!_wantsFrame()) return;
    final plane = image.planes.first;
    final frame = image.format.group == ImageFormatGroup.bgra8888
        ? LumaFrame.fromBgra(
            plane.bytes,
            stride: plane.bytesPerRow,
            width: image.width,
            height: image.height,
          )
        : LumaFrame(
            bytes: plane.bytes,
            stride: plane.bytesPerRow,
            width: image.width,
            height: image.height,
          );
    handleFrame(frame);
  }

  bool _wantsFrame() =>
      !_decoding &&
      !_disposed &&
      _elapsed() - _lastTried >= Duration(milliseconds: 1000 ~/ framesPerSecond);

  /// Offers one frame: it is decoded unless a decode is still running or the
  /// frame rate limit says it is too soon.
  @visibleForTesting
  void handleFrame(LumaFrame frame) {
    if (!_wantsFrame()) return;
    _lastTried = _elapsed();
    _decoding = true;
    unawaited(
      _decode(frame)
          .then((text) {
            if (text != null && !_disposed && _deduper.accept(text)) _codes.add(text);
          })
          .catchError((Object _) {
            // A frame that cannot be decoded is simply skipped.
          })
          .whenComplete(() => _decoding = false),
    );
  }

  @override
  Widget buildPreview(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return const SizedBox.shrink();
    return _CoverPreview(controller: controller);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    final controller = _controller;
    _controller = null;
    unawaited(_release(controller));
    unawaited(_codes.close());
    super.dispose();
  }
}

/// The camera picture scaled to cover the whole area (cropping the overflow).
class _CoverPreview extends StatelessWidget {
  const _CoverPreview({required this.controller});

  final CameraController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CameraValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (!value.isInitialized || value.previewSize == null) return const SizedBox.shrink();
        final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
        // The sensor reports a landscape size; the preview widget turns it.
        final aspect = portrait ? 1 / value.aspectRatio : value.aspectRatio;
        return ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(width: aspect * 1000, height: 1000, child: CameraPreview(controller)),
          ),
        );
      },
    );
  }
}
