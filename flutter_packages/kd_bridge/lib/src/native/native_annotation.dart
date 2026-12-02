import '../api/annotation.dart';

AnnotationState? nativeAnnotationState(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return AnnotationState(
    supported: value['supported'] as bool,
    available: value['available'] as bool,
    active: value['active'] as bool,
    closed: value['closed'] as bool,
    inkInVideo: value['ink_in_video'] as bool? ?? false,
    revision: value['revision'] as int,
  );
}

AnnotationPoint _point(Map<String, dynamic> value) =>
    AnnotationPoint((value['x'] as num).toDouble(), (value['y'] as num).toDouble());

List<AnnotationPoint> _points(Object? value) => List.unmodifiable(
  (value as List<dynamic>).map((point) => _point(point as Map<String, dynamic>)),
);

SharedAnnotationStroke _stroke(Map<String, dynamic> value, List<AnnotationPoint> points) {
  final style = value['style'] as Map<String, dynamic>;
  return SharedAnnotationStroke(
    strokeId: value['stroke_id'] as int,
    participantId: value['participant_id'] as int,
    displayId: value['display_id'] as int,
    style: AnnotationStyle(
      tool: AnnotationTool.values.byName(style['tool'] as String),
      rgba: style['rgba'] as int,
      widthPx: (style['width_px'] as num).toDouble(),
      fadeAfter: Duration(milliseconds: style['fade_after_ms'] as int),
    ),
    points: points,
    endedAt: switch (value['ended_ago_ms']) {
      final int age => DateTime.now().subtract(Duration(milliseconds: age)),
      _ => null,
    },
  );
}

SharedAnnotationUpdate? nativeSharedAnnotation(Map<String, dynamic> value) {
  final participant = value['participant_id'] as int?;
  final strokeId = value['stroke_id'] as int?;
  return switch (value['kind']) {
    'snapshot' => SharedAnnotationSnapshot(
      List.unmodifiable(
        (value['strokes'] as List<dynamic>).cast<Map<String, dynamic>>().map(
          (stroke) => _stroke(stroke, _points(stroke['points'])),
        ),
      ),
    ),
    'start' => SharedAnnotationStart(
      _stroke(value, [_point(value['point'] as Map<String, dynamic>)]),
    ),
    'points' => SharedAnnotationPoints(strokeId!, participant!, _points(value['points'])),
    'end' => SharedAnnotationEnd(strokeId!, participant!),
    'clear' => SharedAnnotationClear(participant!, all: value['all'] as bool),
    'removed' => SharedAnnotationRemoved(
      participant!,
      List.unmodifiable((value['stroke_ids'] as List<dynamic>).cast<int>()),
    ),
    _ => null,
  };
}
