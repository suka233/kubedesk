part of 'recorder.dart';

/// A virtual camera driven by the recorder's simulated clock.
class MediaCamera {
  MediaCamera._(this._run);

  static const _duration = Duration(milliseconds: 700);
  final MediaRecorder _run;
  late final _wide = CameraPose(math.Point(_run.spec.size.width / 2, _run.spec.size.height / 2), 1);
  _CameraMove? _move;
  final _keyframes = <Map<String, Object?>>[];

  /// Moves toward a widget and follows its bounds while it is on screen.
  void focus(
    Finder finder, {
    double zoom = 2,
    Duration duration = _duration,
    double dim = 0,
    double vignette = 0,
    double blur = 0,
  }) => focusRect(
    () {
      Rect? rect;
      finder.runCached(() {
        if (finder.evaluate().length == 1) rect = _run.tester.getRect(finder);
      });
      return rect;
    },
    zoom: zoom,
    duration: duration,
    dim: dim,
    vignette: vignette,
    blur: blur,
  );

  /// Follows a rectangle in scene coordinates, sampled after each frame's
  /// layout. A null rectangle holds the last target until it returns.
  ///
  /// [dim] and [vignette] are opacities and [blur] is a sigma in logical output
  /// pixels. All three fade in with the move. A zero duration cuts immediately.
  void focusRect(
    Rect? Function() rectGetter, {
    double zoom = 2,
    Duration duration = _duration,
    double dim = 0,
    double vignette = 0,
    double blur = 0,
  }) {
    if (!zoom.isFinite || zoom < 1) {
      throw ArgumentError.value(zoom, 'zoom', 'Use a finite magnification of at least 1.');
    }
    if (!(dim >= 0 && dim <= 1 && vignette >= 0 && vignette <= 1)) {
      throw ArgumentError('Camera opacities must be between 0 and 1.');
    }
    if (!blur.isFinite || blur < 0) {
      throw ArgumentError.value(blur, 'blur', 'Use a finite non-negative blur sigma.');
    }
    _start(duration, getter: rectGetter, zoom: zoom, dim: dim, vignette: vignette, blur: blur);
  }

  /// Returns to the whole scene and fades out the focus effects.
  void reset({Duration duration = _duration}) => _start(duration);

  void _start(
    Duration duration, {
    Rect? Function()? getter,
    double zoom = 1,
    double dim = 0,
    double vignette = 0,
    double blur = 0,
  }) {
    if (duration.isNegative) throw ArgumentError.value(duration, 'duration');
    final now = _run.elapsed;
    _move = _CameraMove(
      from: _sample(now, updateTarget: false),
      startedAt: now,
      duration: duration,
      getter: getter,
      zoom: zoom,
      dim: dim,
      vignette: vignette,
      blur: blur,
    );
  }

  _CameraFrame _sample(Duration now, {required bool updateTarget}) {
    final move = _move;
    if (move == null) return (pose: _wide, target: null, dim: 0, vignette: 0, blur: 0);
    if (move.getter case final getter?) {
      if (updateTarget) {
        final rect = getter();
        if (rect != null && rect.isFinite && !rect.isEmpty) {
          if (move.target == null) move.startedAt = now;
          move.target = rect;
        }
      }
      if (move.target == null) return move.from;
    }

    final scene = _run.spec.size;
    final target = move.target;
    final to = target == null
        ? _wide
        : CameraPose(
            math.Point(target.center.dx, target.center.dy),
            move.zoom,
          ).clampedTo(scene.width, scene.height);
    final t = move.duration == Duration.zero
        ? 1.0
        : cameraEaseInOutCubic(
            (now - move.startedAt).inMicroseconds / move.duration.inMicroseconds,
          );
    final from = move.from;
    return (
      pose: from.pose.interpolate(to, t),
      target: t == 1 ? target : Rect.lerp(from.target ?? target, target ?? from.target, t),
      dim: ui.lerpDouble(from.dim, move.dim, t)!,
      vignette: ui.lerpDouble(from.vignette, move.vignette, t)!,
      blur: ui.lerpDouble(from.blur, move.blur, t)!,
    );
  }

  _CameraFrame? _captureFrame() {
    if (_move == null) return null;
    final frame = _sample(_run.elapsed, updateTarget: true);
    final center = frame.pose.center;
    _keyframes.add({
      'frame': _run._frame,
      'center': [center.x, center.y],
      'zoom': frame.pose.zoom,
      if (frame.target case final rect?) 'target': [rect.left, rect.top, rect.width, rect.height],
      'dim': frame.dim,
      'vignette': frame.vignette,
      'blur': frame.blur,
    });
    return frame;
  }
}

typedef _CameraFrame = ({
  CameraPose pose,
  Rect? target,
  double dim,
  double vignette,
  double blur,
});

class _CameraMove {
  _CameraMove({
    required this.from,
    required this.startedAt,
    required this.duration,
    required this.getter,
    required this.zoom,
    required this.dim,
    required this.vignette,
    required this.blur,
  });

  final _CameraFrame from;
  Duration startedAt;
  final Duration duration;
  final Rect? Function()? getter;
  final double zoom;
  final double dim;
  final double vignette;
  final double blur;
  Rect? target;
}

extension on MediaRecorder {
  Future<ui.Image> _captureWithCamera(RenderRepaintBoundary boundary, _CameraFrame? frame) async {
    final outputWidth = (boundary.size.width * spec.pixelRatio).ceil();
    final outputHeight = (boundary.size.height * spec.pixelRatio).ceil();
    final zoomed = frame != null && frame.pose.zoom != 1;
    var view = Offset.zero & boundary.size;
    var pixelRatio = spec.pixelRatio;
    if (zoomed) {
      final crop = frame.pose.crop(boundary.size.width, boundary.size.height);
      view = Rect.fromLTWH(crop.left, crop.top, crop.width, crop.height);
      pixelRatio = outputWidth / view.width;
    }
    final image = zoomed
        ? await (boundary.debugLayer! as OffsetLayer).toImage(view, pixelRatio: pixelRatio)
        : await boundary.toImage(pixelRatio: spec.pixelRatio);
    final effects = frame != null && (frame.dim > 0 || frame.vignette > 0 || frame.blur > 0);
    if (!effects &&
        !spec.fixedPointerSize &&
        image.width == outputWidth &&
        image.height == outputHeight) {
      return image;
    }

    final bounds = Offset.zero & Size(outputWidth.toDouble(), outputHeight.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, bounds);
    // Flutter rounds the layer capture up. Clip any excess pixels while
    // keeping the same scene-to-output scale for the mask and pointer.
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final drawSize = Size(
      math.max(imageSize.width, bounds.width),
      math.max(imageSize.height, bounds.height),
    );
    void drawImage(Paint paint) {
      if (drawSize == imageSize) {
        canvas.drawImage(image, Offset.zero, paint);
      } else {
        canvas.drawImageRect(image, Offset.zero & imageSize, Offset.zero & drawSize, paint);
      }
    }

    Offset project(Offset at) => (at - view.topLeft) * pixelRatio;
    canvas.clipRect(bounds);
    drawImage(Paint());
    final target = frame?.target;
    if (frame != null && target != null && (frame.dim > 0 || frame.blur > 0)) {
      final feather = 12 * spec.pixelRatio;
      final opening = Rect.fromPoints(
        project(target.topLeft),
        project(target.bottomRight),
      ).inflate(2 * feather);
      canvas.saveLayer(bounds, Paint());
      if (frame.blur > 0) {
        final sigma = frame.blur * spec.pixelRatio;
        drawImage(
          Paint()
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.clamp,
            ),
        );
      }
      if (frame.dim > 0) {
        canvas.drawRect(bounds, Paint()..color = Colors.black.withValues(alpha: frame.dim));
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(opening, Radius.circular(feather)),
        Paint()
          ..blendMode = BlendMode.dstOut
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, feather),
      );
      canvas.restore();
    }
    if (frame != null && frame.vignette > 0) {
      canvas
        ..save()
        ..translate(bounds.center.dx, bounds.center.dy)
        ..scale(bounds.width / 2, bounds.height / 2)
        ..drawRect(
          const Rect.fromLTRB(-1, -1, 1, 1),
          Paint()
            ..shader = ui.Gradient.radial(
              Offset.zero,
              math.sqrt2,
              [const Color(0x00000000), Colors.black.withValues(alpha: frame.vignette)],
              [0.45, 1],
            ),
        )
        ..restore();
    }
    if (spec.fixedPointerSize) {
      final pointer = _overlay.value;
      Offset logical(Offset at) => project(at) / spec.pixelRatio;
      canvas
        ..save()
        ..scale(spec.pixelRatio);
      _PointerPainter.draw(canvas, (
        position: pointer.position == null ? null : logical(pointer.position!),
        click: pointer.click == null ? null : logical(pointer.click!),
        wave: pointer.wave,
        fingers: pointer.fingers.map(logical).toList(),
        arrow: pointer.arrow,
      ), touch: spec.touch);
      foreground?.call(canvas, spec.size);
      canvas.restore();
    }
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(outputWidth, outputHeight);
    } finally {
      picture.dispose();
      image.dispose();
    }
  }
}
