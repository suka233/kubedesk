import 'dart:async';

import '../api/annotation.dart';
import '../api/collaboration.dart';
import '../api/errors.dart';
import '../shared_annotation_store.dart';

/// Produces shared strokes and snapshots from the mock collaboration roster.
class MockSharedAnnotations extends SharedAnnotationStore {
  MockSharedAnnotations(this._roster, {required super.supported});

  final CollaborationState Function() _roster;
  int _nextStroke = 0;

  /// Starts a stroke using the caller's style and returns its stable ID.
  int simulateStart(
    int participantId, {
    required int displayId,
    required AnnotationStyle style,
    required AnnotationPoint point,
  }) {
    if (!_roster().participants.any((person) => person.id == participantId)) {
      throw const KdError('unavailable', 'Unknown annotation participant');
    }
    final strokeId = ++_nextStroke;
    if (supported) {
      apply(
        SharedAnnotationStart(
          SharedAnnotationStroke(
            strokeId: strokeId,
            participantId: participantId,
            displayId: displayId,
            style: style,
            points: List.unmodifiable([point]),
          ),
        ),
      );
    }
    return strokeId;
  }

  void simulatePoints(int participantId, int strokeId, List<AnnotationPoint> points) {
    if (supported) {
      apply(SharedAnnotationPoints(strokeId, participantId, List.unmodifiable(points)));
    }
  }

  void simulateEnd(int participantId, int strokeId) {
    if (supported) apply(SharedAnnotationEnd(strokeId, participantId));
  }

  void simulateClear(int participantId, {required bool all}) {
    if (supported) apply(SharedAnnotationClear(participantId, all: all));
  }

  /// Simulates importing what was still visible at the time of joining.
  void simulateSnapshot(List<SharedAnnotationStroke> strokes) {
    for (final stroke in strokes) {
      if (_nextStroke < stroke.strokeId) _nextStroke = stroke.strokeId;
    }
    if (supported) apply(SharedAnnotationSnapshot(List.unmodifiable(strokes)));
  }
}

/// Simulates authorization and canvas invalidation without a native display.
mixin MockSessionAnnotation implements SessionAnnotationAccess, SessionSharedAnnotationProvider {
  bool get mockAnnotationSupported;
  bool get mockAnnotationGranted;
  bool isMockAnnotationDisplay(int id);
  bool get mockSharedAnnotationSupported;
  CollaborationState get mockAnnotationCollaboration;

  late final mockSharedAnnotations = MockSharedAnnotations(
    () => mockAnnotationCollaboration,
    supported: mockSharedAnnotationSupported,
  );
  @override
  SharedAnnotationView get annotationView => mockSharedAnnotations;

  final _annotations = StreamController<AnnotationState>.broadcast();
  late AnnotationState _annotation = AnnotationState(
    supported: mockAnnotationSupported,
    available: mockAnnotationSupported && mockAnnotationGranted,
    revision: mockAnnotationSupported ? 1 : 0,
  );
  bool _drawing = false;
  int? _stroke;

  @override
  AnnotationState get annotationState => _annotation;

  @override
  Stream<AnnotationState> get annotationChanges => _annotations.stream;

  void _requireAnnotation() {
    if (!_annotation.available) {
      throw KdError(
        _annotation.supported ? KdErrorCode.permissionDenied : 'unsupported',
        'Annotation is unavailable',
      );
    }
  }

  void _resetAnnotation({required bool available, bool closed = false}) {
    _drawing = false;
    _stroke = null;
    _annotation = AnnotationState(
      supported: _annotation.supported,
      available: available,
      closed: closed,
      revision: _annotation.revision + 1,
    );
    if (!_annotations.isClosed) _annotations.add(_annotation);
  }

  void updateMockAnnotationPermission(bool granted) {
    if (_annotation.supported && !_annotation.closed && _annotation.available != granted) {
      if (mockAnnotationCollaboration.selfId case final int own when !granted) {
        mockSharedAnnotations.simulateClear(own, all: false);
      }
      _resetAnnotation(available: granted);
    }
  }

  /// Simulates the remote host clearing all ink.
  void simulateRemoteAnnotationClear() {
    mockSharedAnnotations.simulateClear(0, all: true);
    if (_annotation.available) _resetAnnotation(available: true);
  }

  /// Simulates the remote host clearing and closing annotation in this connection.
  void simulateRemoteAnnotationClosed() {
    mockSharedAnnotations.reset(supported: false);
    if (_annotation.supported && !_annotation.closed) {
      _resetAnnotation(available: false, closed: true);
    }
  }

  @override
  Future<void> startAnnotation({
    required int displayId,
    required AnnotationStyle style,
    required AnnotationPoint point,
  }) async {
    _requireAnnotation();
    if (_drawing ||
        !isMockAnnotationDisplay(displayId) ||
        !validAnnotationPoint(point) ||
        !style.widthPx.isFinite ||
        style.widthPx < 1 ||
        style.widthPx > 128 ||
        style.rgba < 0 ||
        style.rgba > 0xffffffff ||
        style.fadeAfter.isNegative ||
        style.fadeAfter > const Duration(minutes: 1)) {
      throw const KdError('invalid_argument', 'Invalid annotation start');
    }
    _drawing = true;
    if (mockAnnotationCollaboration.selfId case final own?) {
      _stroke = mockSharedAnnotations.simulateStart(
        own,
        displayId: displayId,
        style: style,
        point: point,
      );
    }
  }

  @override
  Future<void> addAnnotationPoints(List<AnnotationPoint> points) async {
    _requireAnnotation();
    if (!_drawing || points.isEmpty || points.length > 64 || !points.every(validAnnotationPoint)) {
      throw const KdError('invalid_argument', 'Invalid annotation points');
    }
    if ((mockAnnotationCollaboration.selfId, _stroke) case (final own?, final stroke?)) {
      mockSharedAnnotations.simulatePoints(own, stroke, points);
    }
  }

  @override
  Future<void> endAnnotation() async {
    _requireAnnotation();
    if (!_drawing) throw const KdError('invalid_argument', 'No active stroke');
    _drawing = false;
    if ((mockAnnotationCollaboration.selfId, _stroke) case (final own?, final stroke?)) {
      mockSharedAnnotations.simulateEnd(own, stroke);
    }
    _stroke = null;
  }

  @override
  Future<void> clearAnnotations() async {
    if (!mockSharedAnnotations.supported || _annotation.closed) _requireAnnotation();
    final state = mockAnnotationCollaboration;
    if (mockSharedAnnotations.supported &&
        (state.selfId == null || state.holderId != state.selfId)) {
      throw const KdError('control_required', 'Only the current operator can clear all ink');
    }
    mockSharedAnnotations.simulateClear(state.selfId ?? 0, all: true);
    _resetAnnotation(available: _annotation.available);
  }

  @override
  Future<void> clearMyAnnotations() async {
    if (!mockSharedAnnotations.supported) _requireAnnotation();
    if (mockAnnotationCollaboration.selfId case final own?) {
      mockSharedAnnotations.simulateClear(own, all: false);
    }
    _resetAnnotation(available: _annotation.available);
  }

  @override
  Future<void> closeAnnotations() async {
    _requireAnnotation();
    await clearMyAnnotations();
  }

  void disposeAnnotation() {
    simulateRemoteAnnotationClosed();
    unawaited(_annotations.close());
    unawaited(mockSharedAnnotations.dispose());
  }
}

bool validAnnotationPoint(AnnotationPoint point) =>
    point.x.isFinite &&
    point.y.isFinite &&
    point.x >= 0 &&
    point.x <= 1 &&
    point.y >= 0 &&
    point.y <= 1;
