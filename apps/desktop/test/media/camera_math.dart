import 'dart:math' as math;

/// The center of a camera crop, in scene pixels, and its magnification.
class CameraPose {
  const CameraPose(this.center, this.zoom);

  final math.Point<double> center;
  final double zoom;

  /// Moves the center just enough for the entire crop to fit in the scene.
  CameraPose clampedTo(double width, double height) {
    final halfWidth = width / zoom / 2;
    final halfHeight = height / zoom / 2;
    return CameraPose(
      math.Point(
        center.x.clamp(halfWidth, width - halfWidth),
        center.y.clamp(halfHeight, height - halfHeight),
      ),
      zoom,
    );
  }

  /// Interpolates magnification logarithmically. Resize and translate the crop
  /// by the same fraction of the change in its width, so both crops share a
  /// fixed center of scaling. Equal magnifications give a straight pan.
  CameraPose interpolate(CameraPose target, double progress) {
    if (progress == 0) return this;
    if (progress == 1) return target;
    final logRatio = math.log(target.zoom / zoom);
    final magnification = zoom * math.exp(logRatio * progress);
    final travel = logRatio.abs() < 1e-6
        // First two terms of the limit avoid cancellation for nearly equal zooms.
        ? progress + logRatio * progress * (1 - progress) / 2
        : (1 - math.exp(-logRatio * progress)) / (1 - math.exp(-logRatio));
    return CameraPose(
      center + (target.center - center) * travel,
      magnification,
    );
  }

  /// The in-bounds crop at this pose.
  math.Rectangle<double> crop(double width, double height) {
    final cropWidth = width / zoom;
    final cropHeight = height / zoom;
    return math.Rectangle(
      (center.x - cropWidth / 2).clamp(0.0, width - cropWidth),
      (center.y - cropHeight / 2).clamp(0.0, height - cropHeight),
      cropWidth,
      cropHeight,
    );
  }
}

/// The easeInOutCubic Bézier, evaluated at a fraction of elapsed time.
double cameraEaseInOutCubic(double time) {
  if (time <= 0) return 0;
  if (time >= 1) return 1;
  // Invert the monotonic x coordinate before evaluating y at the same point.
  var low = 0.0;
  var high = 1.0;
  for (var step = 0; step < 32; step++) {
    final middle = (low + high) / 2;
    if (_cubic(middle, 0.645, 0.355) < time) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return _cubic((low + high) / 2, 0.045, 1);
}

double _cubic(double t, double a, double b) {
  final rest = 1 - t;
  return 3 * rest * rest * t * a + 3 * rest * t * t * b + t * t * t;
}
