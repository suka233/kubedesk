import 'dart:async';
import 'dart:ui' as ui;

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/native_cursor.dart';

import '../session/_harness.dart';

/// A session that takes annotations, with the state the test gives by hand, and
/// that records what is sent: `start 1 pen ff3b30ff w=6.0 fade=0 @0.25,0.5`,
/// `points 0.1,0.2 0.3,0.4`, `end`, `clear`, `close`.
class FakeAnnotationSession extends FakeRemoteSession
    implements SessionAnnotationAccess, SessionAssistance {
  FakeAnnotationSession({
    super.displays,
    super.state,
    bool supported = true,
    bool available = true,
    Set<SessionPermission>? grants,
  }) : _grants = grants ?? {SessionPermission.input, SessionPermission.annotation},
       _annotation = AnnotationState(
         supported: supported,
         available: available,
         revision: supported ? 1 : 0,
       );

  /// What was sent, in order.
  final List<String> sent = [];

  /// When set, the next call fails with it.
  Object? failWith;

  AnnotationState _annotation;
  Set<SessionPermission> _grants;
  final _annotationC = StreamController<AnnotationState>.broadcast();
  final _grantsC = StreamController<Set<SessionPermission>>.broadcast();

  String _p(AnnotationPoint p) => '${_n(p.x)},${_n(p.y)}';
  static String _n(double v) => v.toStringAsFixed(4);

  Future<void> _record(String entry) async {
    sent.add(entry);
    final error = failWith;
    if (error != null) {
      failWith = null;
      throw error;
    }
  }

  /// The other side's whiteboard changed.
  void emitAnnotation({
    bool? available,
    bool? closed,
    bool bump = false,
    bool? active,
    bool? supported,
  }) {
    _annotation = AnnotationState(
      supported: supported ?? _annotation.supported,
      available: available ?? _annotation.available,
      active: active ?? _annotation.active,
      closed: closed ?? _annotation.closed,
      revision: _annotation.revision + (bump ? 1 : 0),
    );
    _annotationC.add(_annotation);
  }

  /// The other side replaced what this session may do.
  void emitGrants(Set<SessionPermission> grants) {
    _grants = grants;
    _grantsC.add(grants);
  }

  @override
  AnnotationState get annotationState => _annotation;
  @override
  Stream<AnnotationState> get annotationChanges => _annotationC.stream;

  @override
  Future<void> startAnnotation({
    required int displayId,
    required AnnotationStyle style,
    required AnnotationPoint point,
  }) => _record(
    'start $displayId ${style.tool.name} ${style.rgba.toRadixString(16)} '
    'w=${style.widthPx} fade=${style.fadeAfter.inSeconds} @${_p(point)}',
  );

  @override
  Future<void> addAnnotationPoints(List<AnnotationPoint> points) =>
      _record('points ${points.map(_p).join(' ')}');

  @override
  Future<void> endAnnotation() => _record('end');

  @override
  Future<void> clearAnnotations() => _record('clear');

  @override
  Future<void> closeAnnotations() => _record('close');

  // The assistance interface, of which only the grants are used.
  @override
  AssistanceState get assistanceState => const AssistanceState();
  @override
  Stream<AssistanceState> get assistanceChanges => const Stream.empty();
  @override
  Set<SessionPermission> get grantedPermissions => _grants;
  @override
  Stream<Set<SessionPermission>> get permissionChanges => _grantsC.stream;
  @override
  Future<void> setAudio({required bool enabled, double? volume}) async {}
  @override
  Future<void> setPrivacy({required bool enabled, bool blockLocalInput = false}) async {}
  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) async {}
  @override
  Future<void> startRecording(String path) async {}
  @override
  Future<void> stopRecording() async {}
}

/// A session that takes annotations and also agreed on cursor follow with the
/// other side.
class FollowAnnotationSession extends FakeAnnotationSession implements SessionCursorFollowAccess {
  FollowAnnotationSession({super.displays});

  @override
  bool cursorFollow = true;
}

/// The operating system pointer, as the tests see it.
class FakeNativeCursor implements NativeCursor {
  /// What it was asked, for example `show 12x20`, `restore`.
  final List<String> calls = [];

  @override
  bool supported = true;

  @override
  Future<void> show({
    required ui.Image image,
    required ui.Offset hotspot,
    required double imageScale,
  }) async => calls.add('show ${image.width}x${image.height}');

  @override
  Future<void> restore() async => calls.add('restore');

  int get shown => calls.where((c) => c.startsWith('show')).length;
  int get restored => calls.where((c) => c == 'restore').length;
}
