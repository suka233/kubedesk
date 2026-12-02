import 'client.dart';
import 'errors.dart';
import 'session.dart';

enum AnnotationTool { pen, highlighter, arrow, rectangle, eraser }

/// Fractions of the selected display measured from its top-left corner.
class AnnotationPoint {
  const AnnotationPoint(this.x, this.y);

  final double x;
  final double y;
}

/// The width is in physical display pixels and the color is 0xRRGGBBAA.
class AnnotationStyle {
  const AnnotationStyle({
    required this.tool,
    required this.rgba,
    required this.widthPx,
    this.fadeAfter = Duration.zero,
  });

  final AnnotationTool tool;
  final int rgba;
  final double widthPx;

  /// Delay after the stroke ends. Zero keeps the ink until it is cleared.
  final Duration fadeAfter;
}

/// Availability and the current whiteboard revision for one session.
class AnnotationState {
  const AnnotationState({
    this.supported = false,
    this.available = false,
    this.active = false,
    this.closed = false,
    this.inkInVideo = false,
    this.revision = 0,
  });

  final bool supported;
  final bool available;

  /// This controller has annotated since the last clear, on the host panel.
  final bool active;

  /// The host closed annotation for this connection.
  final bool closed;

  /// The current desktop's visible ink can appear in the video stream.
  final bool inkInVideo;

  /// On change, discard local ink and cancel the current gesture.
  final int revision;
}

/// The controller draws its local preview and sends samples using this adapter.
abstract interface class SessionAnnotationAccess {
  AnnotationState get annotationState;
  Stream<AnnotationState> get annotationChanges;

  Future<void> startAnnotation({
    required int displayId,
    required AnnotationStyle style,
    required AnnotationPoint point,
  });

  /// Adds up to 64 points. The core combines samples arriving within 16 ms.
  Future<void> addAnnotationPoints(List<AnnotationPoint> points);
  Future<void> endAnnotation();

  /// Clears the shared whiteboard on the host.
  Future<void> clearAnnotations();

  /// Clears only this controller's ink and ends its current annotation.
  Future<void> closeAnnotations();
}

/// Whiteboard actions in the local host panel.
abstract interface class HostAnnotationAccess {
  Future<void> clearHostAnnotations();
  Future<void> closeHostAnnotations();
}

/// A stroke in the current shared whiteboard. Points use display-relative fractions.
class SharedAnnotationStroke {
  const SharedAnnotationStroke({
    required this.strokeId,
    required this.participantId,
    required this.displayId,
    required this.style,
    required this.points,
    this.endedAt,
  });

  final int strokeId;
  final int participantId;
  final int displayId;
  final AnnotationStyle style;
  final List<AnnotationPoint> points;

  /// Time on the local clock, for rendering the fade. Null while drawing.
  final DateTime? endedAt;
}

sealed class SharedAnnotationUpdate {
  const SharedAnnotationUpdate();
}

/// Replaces the current shared ink, including after joining or switching displays.
final class SharedAnnotationSnapshot extends SharedAnnotationUpdate {
  const SharedAnnotationSnapshot(this.strokes);
  final List<SharedAnnotationStroke> strokes;
}

final class SharedAnnotationStart extends SharedAnnotationUpdate {
  const SharedAnnotationStart(this.stroke);
  final SharedAnnotationStroke stroke;
}

final class SharedAnnotationPoints extends SharedAnnotationUpdate {
  const SharedAnnotationPoints(this.strokeId, this.participantId, this.points);
  final int strokeId;
  final int participantId;
  final List<AnnotationPoint> points;
}

final class SharedAnnotationEnd extends SharedAnnotationUpdate {
  const SharedAnnotationEnd(this.strokeId, this.participantId);
  final int strokeId;
  final int participantId;
}

final class SharedAnnotationClear extends SharedAnnotationUpdate {
  const SharedAnnotationClear(this.participantId, {required this.all});
  final int participantId;
  final bool all;
}

/// Ink removed by an eraser or when the host's board reaches its limit.
final class SharedAnnotationRemoved extends SharedAnnotationUpdate {
  const SharedAnnotationRemoved(this.participantId, this.strokeIds);
  final int participantId;
  final List<int> strokeIds;
}

/// Shared whiteboard reception, including for view-only and mobile controllers.
abstract interface class SharedAnnotationView {
  bool get supported;
  List<SharedAnnotationStroke> get snapshot;
  Stream<SharedAnnotationUpdate> get updates;
}

/// Optional shared whiteboard provider for a remote session.
abstract interface class SessionSharedAnnotationProvider {
  SharedAnnotationView get annotationView;
  Future<void> clearMyAnnotations();
}

extension RemoteSessionAnnotation on RemoteSession {
  SessionAnnotationAccess? get annotation {
    final value = this;
    return value is SessionAnnotationAccess ? value as SessionAnnotationAccess : null;
  }

  SharedAnnotationView? get sharedAnnotations {
    final value = this;
    return value is SessionSharedAnnotationProvider
        ? (value as SessionSharedAnnotationProvider).annotationView
        : null;
  }

  /// Cancels the current gesture and clears only this participant's ink.
  Future<void> clearMyAnnotations() async {
    final value = this;
    if (value is SessionSharedAnnotationProvider) {
      await (value as SessionSharedAnnotationProvider).clearMyAnnotations();
    } else if (annotation case final access?) {
      await access.closeAnnotations();
    } else {
      throw const KdError('unsupported', 'Annotations are unavailable');
    }
  }
}

extension KubeDeskClientAnnotation on KubeDeskClient {
  HostAnnotationAccess? get hostAnnotation {
    final value = this;
    return value is HostAnnotationAccess ? value as HostAnnotationAccess : null;
  }
}
