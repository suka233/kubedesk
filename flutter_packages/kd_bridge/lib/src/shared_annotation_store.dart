import 'dart:async';

import 'api/annotation.dart';

/// Reduces shared whiteboard events for views that open after the session begins.
class SharedAnnotationStore implements SharedAnnotationView {
  SharedAnnotationStore({this.supported = false});

  @override
  bool supported;
  final _ink = <int, SharedAnnotationStroke>{};
  final _updates = StreamController<SharedAnnotationUpdate>.broadcast();

  @override
  Stream<SharedAnnotationUpdate> get updates => _updates.stream;

  static bool _visible(SharedAnnotationStroke stroke, DateTime now) =>
      stroke.endedAt == null ||
      stroke.style.fadeAfter == Duration.zero ||
      now.isBefore(stroke.endedAt!.add(stroke.style.fadeAfter + const Duration(milliseconds: 400)));

  @override
  List<SharedAnnotationStroke> get snapshot {
    final now = DateTime.now();
    return List.unmodifiable(_ink.values.where((stroke) => _visible(stroke, now)));
  }

  void reset({required bool supported}) {
    this.supported = supported;
    apply(const SharedAnnotationSnapshot([]));
  }

  void apply(SharedAnnotationUpdate update) {
    switch (update) {
      case SharedAnnotationSnapshot(:final strokes):
        _ink
          ..clear()
          ..addEntries(strokes.map((stroke) => MapEntry(stroke.strokeId, stroke)));
      case SharedAnnotationStart(:final stroke):
        if (stroke.style.tool != AnnotationTool.eraser) {
          final now = DateTime.now();
          _ink.removeWhere((_, stroke) => !_visible(stroke, now));
          if (_ink.length >= 512) _ink.remove(_ink.keys.first);
          _ink[stroke.strokeId] = stroke;
        }
      case SharedAnnotationPoints(:final strokeId, :final points):
        if (_ink[strokeId] case final stroke?) {
          final shape =
              stroke.style.tool == AnnotationTool.arrow ||
              stroke.style.tool == AnnotationTool.rectangle;
          final samples = shape
              ? [stroke.points.first, points.last]
              : [...stroke.points, ...points.take(4096 - stroke.points.length)];
          _ink[strokeId] = _replace(stroke, points: List.unmodifiable(samples));
        }
      case SharedAnnotationEnd(:final strokeId):
        if (_ink[strokeId] case final stroke?) {
          _ink[strokeId] = _replace(stroke, endedAt: DateTime.now());
        }
      case SharedAnnotationClear(:final all, :final participantId):
        _ink.removeWhere((_, stroke) => all || stroke.participantId == participantId);
      case SharedAnnotationRemoved(:final strokeIds):
        for (final id in strokeIds) {
          _ink.remove(id);
        }
    }
    if (!_updates.isClosed) _updates.add(update);
  }

  SharedAnnotationStroke _replace(
    SharedAnnotationStroke stroke, {
    List<AnnotationPoint>? points,
    DateTime? endedAt,
  }) => SharedAnnotationStroke(
    strokeId: stroke.strokeId,
    participantId: stroke.participantId,
    displayId: stroke.displayId,
    style: stroke.style,
    points: points ?? stroke.points,
    endedAt: endedAt ?? stroke.endedAt,
  );

  Future<void> dispose() => _updates.close();
}
