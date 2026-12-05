import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/annotation/annotation_live.dart';
import 'package:kubedesk_desktop/features/annotation/shared_ink.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_notices.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_overlay.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_panel.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'recorder.dart';
import 'scene_support.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `collaboration` and the README clip.
void registerCollaborationScenes() {
  mediaScene(
    'collaboration',
    stageSpec(const Duration(milliseconds: 14200), const Duration(milliseconds: 13500)),
    _collaboration,
  );
  mediaScene(
    'collaboration-short',
    stageSpec(const Duration(milliseconds: 8000), const Duration(milliseconds: 7400)),
    _collaborationShort,
  );
}

const _window = Size(1008, 616);
const _origin = Offset(56, 42);
const _screen = Size(1920, 1080);

/// A point on the first display, as fractions of its width and height.
CollaborationPoint _at(double x, double y) => CollaborationPoint(displayId: 1, x: x, y: y);

/// Waypoints in seconds and display fractions, and where a walker along them is
/// at a time. Before the first and after the last it is nowhere.
typedef _Path = List<(double, double, double)>;

CollaborationPoint? _along(_Path path, double seconds, {bool stayAtEnd = false}) {
  if (seconds < path.first.$1) return null;
  for (var i = 1; i < path.length; i++) {
    if (seconds <= path[i].$1) {
      final a = path[i - 1];
      final b = path[i];
      final t = Curves.easeInOut.transform((seconds - a.$1) / (b.$1 - a.$1));
      return _at(a.$2 + (b.$2 - a.$2) * t, a.$3 + (b.$3 - a.$3) * t);
    }
  }
  return stayAtEnd ? _at(path.last.$2, path.last.$3) : null;
}

List<AnnotationPoint> _ellipse(double cx, double cy, double rx, double ry, {int steps = 36}) => [
  for (var i = 0; i <= steps; i++)
    AnnotationPoint(
      cx + rx * math.cos(i / steps * 2 * math.pi - math.pi * 0.6),
      cy + ry * math.sin(i / steps * 2 * math.pi - math.pi * 0.6),
    ),
];

/// A frame around a row of cards (fractions of the display), along its sides.
List<Offset> _frame(Rect rect, {int perSide = 2}) {
  final corners = [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft, rect.topLeft];
  return [
    for (var side = 0; side < 4; side++)
      for (var step = side == 0 ? 0 : 1; step <= perSide; step++)
        Offset.lerp(corners[side], corners[side + 1], step / perSide)!,
  ];
}

/// A pen stroke of somebody else that is drawn as the clock of the recording
/// passes [start] and [start] plus [length] seconds.
class _GuestStroke {
  _GuestStroke(this.ink, this.person, this.points, this.start, this.length);

  final MockSharedAnnotations ink;
  final int person;
  final List<AnnotationPoint> points;
  final double start;
  final double length;
  int? _stroke;
  var _drawn = 1;

  void update(double seconds, AnnotationStyle style) {
    if (seconds < start || _drawn >= points.length && _stroke == null) return;
    final id = _stroke ??= ink.simulateStart(
      person,
      displayId: 1,
      style: style,
      point: points.first,
    );
    final to = (points.length * ((seconds - start) / length).clamp(0.0, 1.0))
        .ceil()
        .clamp(1, points.length);
    if (to > _drawn) {
      ink.simulatePoints(person, id, points.sublist(_drawn, to));
      _drawn = to;
    }
    if (_drawn == points.length && !_ended) {
      ink.simulateEnd(person, id);
      _ended = true;
    }
  }

  bool _ended = false;
}

/// Opens the session of the controller with the front desk computer on the
/// stage, the way it is when the recording starts.
Future<MockRemoteSession> _openCollaboration(MediaRecorder run) async {
  final client = await run.startClient(DevicePlatform.macos, rasterScale: 2);
  final home = await desktopShell(client, _window);
  final window = ValueNotifier<Size>(_window);
  addTearDown(window.dispose);
  await mountDesktop(run, SignatureStage(window: window, origin: _origin, child: home));

  final peer = client.currentRecentConnections.firstWhere(
    (device) => device.platform == DevicePlatform.windows,
  );
  final connecting = client.connect(
    ConnectRequest(peerId: peer.peerId, password: MockKubeDeskClient.peerOneTimePassword),
  );
  await run.tester.pump(const Duration(seconds: 1));
  final session = await connecting as MockRemoteSession;
  CollaborationLive.of(session, clock: () => run.elapsed);
  SharedInkLive.of(session, clock: () => run.elapsed);
  AnnotationLive.of(session, clock: () => run.elapsed);
  SessionViewState.of(session).toolbarPinned = true;
  Workspace.instance.openSession(session);
  await run.tester.pump();
  await run.tester.pump(const Duration(milliseconds: 400));
  return session;
}

/// The camera cue that frames the notice of somebody joining and the avatars
/// in the toolbar, once the notice is there.
VoidCallback _joinShot(MediaRecorder run, {double zoom = 2.45}) => () {
  final notice = run.tester.getRect(find.byType(CollaborationToasts));
  final avatars = run.tester.getRect(find.byType(CollaborationButton));
  final area = notice.expandToInclude(avatars);
  run.camera.focusRect(
    () => area.inflate(6),
    zoom: zoom,
    duration: const Duration(milliseconds: 850),
    dim: 0.32,
    vignette: 0.11,
    blur: 1.6,
  );
};

/// The camera cue that follows the pointer of a person, with its name, a little
/// behind it.
VoidCallback _pointerShot(MediaRecorder run, int Function() person, {double zoom = 2.35}) => () {
  final pointer = find.byKey(ValueKey('collab-pointer-${person()}'));
  final flag = find.descendant(of: pointer, matching: find.byType(NameFlag));
  run.camera.focusRect(
    lagging(() {
      if (pointer.evaluate().isEmpty) return null;
      final arrow = run.tester.getTopLeft(pointer) & const Size(15, 22);
      return flag.evaluate().isEmpty ? arrow : arrow.expandToInclude(run.tester.getRect(flag));
    }),
    zoom: zoom,
    duration: const Duration(milliseconds: 850),
    dim: 0.24,
    vignette: 0.09,
    blur: 1.4,
  );
};

/// The viewer's own mark: the annotation tool from the toolbar, and a frame
/// drawn with the pointer along the sides of [outline] (fractions of the
/// display).
Future<void> _drawOwn(
  MediaRecorder run,
  MockRemoteSession session,
  List<Offset> outline, {
  Duration travel = const Duration(milliseconds: 800),
  Duration side = const Duration(milliseconds: 120),
}) async {
  Offset onDisplay(Offset p) => remotePoint(run.tester, Offset(p.dx * _screen.width, p.dy * _screen.height));
  await run.clickOn(
    find.byKey(const ValueKey('annotate-toolbar-button')),
    travel: travel,
    settle: const Duration(milliseconds: 150),
  );
  await run.wait(const Duration(milliseconds: 350));
  final mine = AnnotationLive.of(session)!;
  await run.moveToPoint(onDisplay(outline.first), duration: const Duration(milliseconds: 450));
  mine.beginStroke(outline.first);
  for (final point in outline.skip(1)) {
    await run.moveToPoint(onDisplay(point), duration: side, bend: 0);
    mine.extendStroke(point);
  }
  mine.endStroke();
}

AnnotationStyle _penOf(MockRemoteSession session, int person) => AnnotationStyle(
  tool: AnnotationTool.pen,
  rgba: participantInkRgba(session.mockCollaboration.state.byId(person)!.colorIndex),
  widthPx: 7,
);

/// The camera cue on the toolbar entry of the people, with the line that says
/// who is operating, which moves as that line comes.
VoidCallback _operatingShot(MediaRecorder run, {double zoom = 2.4}) => () {
  final button = find.byType(CollaborationButton);
  run.camera.focusRect(
    lagging(() => button.evaluate().isEmpty ? null : run.tester.getRect(button).inflate(14)),
    zoom: zoom,
    duration: const Duration(milliseconds: 800),
    dim: 0.3,
    vignette: 0.1,
    blur: 1.5,
  );
};

Future<void> _collaboration(MediaRecorder run) async {
  final session = await _openCollaboration(run);
  final room = session.mockCollaboration;
  final me = room.state.selfId!;
  room.simulateHolder(me);

  const guestPath = <(double, double, double)>[
    (2.3, 0.82, 0.30),
    (3.4, 0.58, 0.36),
    (4.2, 0.43, 0.41),
    (5.1, 0.47, 0.35),
  ];
  const operatorPath = <(double, double, double)>[
    (7.5, 0.47, 0.35),
    (8.2, 0.24, 0.45),
    (8.9, 0.34, 0.42),
  ];
  int? leo;
  var leoOperates = false;
  _GuestStroke? circle;
  final camera = CameraCues(run);
  run.beforeFrame = () {
    session.debugRenderFrame();
    final seconds = run.elapsed.inMicroseconds / 1000000;
    if (leo case final person?) {
      if (!leoOperates) {
        room.simulatePointer(person, _along(guestPath, seconds, stayAtEnd: true));
      } else if (_along(operatorPath, seconds, stayAtEnd: true) case final point?) {
        room.simulateHolderPosition(point);
        session.simulateRemoteCursorMove(Offset(point.x * _screen.width, point.y * _screen.height));
      }
      circle?.update(seconds, _penOf(session, person));
    }
    camera.fire();
  };
  Offset onScreen(Offset remote) => remotePoint(run.tester, remote);

  // The notice and the avatars, the pointer with its name, the request with its
  // Allow button, who is operating; then the whole stage again.
  camera.at(1.1, _joinShot(run));
  camera.at(2.85, _pointerShot(run, () => leo!));
  camera.at(5.55, () {
    final card = run.tester.getRect(find.byKey(ValueKey('collab-request-$leo')));
    final avatars = run.tester.getRect(find.byType(CollaborationButton));
    final area = card.expandToInclude(avatars).inflate(8);
    run.camera.focusRect(
      () => area,
      zoom: 2.1,
      duration: const Duration(milliseconds: 900),
      dim: 0.3,
      vignette: 0.1,
      blur: 1.5,
    );
  });
  camera.at(7.45, _operatingShot(run));
  camera.at(9.0, () => run.camera.reset(duration: const Duration(milliseconds: 950)));

  await run.place(onScreen(const Offset(960, 540)));
  await run.until(1.0);

  // The second person comes in: a notice, and their avatar in the toolbar.
  leo = room.simulateJoin(
    run.locale.languageCode == 'zh' ? MockDemo.leo.zh : MockDemo.leo.en,
    platform: CollaborationPlatform.web,
  );
  circle = _GuestStroke(
    session.mockSharedAnnotations,
    leo,
    _ellipse(0.35, 0.425, 0.19, 0.15),
    9.2,
    1.3,
  );
  await run.until(5.2);
  expect(room.state.participants.length, 3);

  // They ask for control; the viewer allows it.
  room.simulateControlRequest(leo);
  await run.until(5.9);
  await run.clickOn(
    find.byKey(ValueKey('collab-request-allow-$leo')),
    travel: const Duration(milliseconds: 1050),
    settle: const Duration(milliseconds: 250),
  );
  await run.until(7.3);
  expect(room.state.holderId, leo);
  leoOperates = true;

  // The operator marks the picture, and then the viewer does, in their own colour.
  await run.until(9.5);
  await _drawOwn(run, session, _frame(const Rect.fromLTRB(0.19, 0.585, 0.52, 0.775)));
  await run.until(14.0);
}

Future<void> _collaborationShort(MediaRecorder run) async {
  final session = await _openCollaboration(run);
  final room = session.mockCollaboration;
  room.simulateHolder(room.state.selfId!);

  const guestPath = <(double, double, double)>[
    (1.5, 0.82, 0.30),
    (2.4, 0.58, 0.36),
    (3.2, 0.43, 0.41),
    (4.0, 0.47, 0.35),
  ];
  int? leo;
  _GuestStroke? circle;
  final camera = CameraCues(run);
  run.beforeFrame = () {
    session.debugRenderFrame();
    final seconds = run.elapsed.inMicroseconds / 1000000;
    if (leo case final person?) {
      room.simulatePointer(person, _along(guestPath, seconds, stayAtEnd: true));
      circle?.update(seconds, _penOf(session, person));
    }
    camera.fire();
  };
  camera.at(0.6, _joinShot(run));
  camera.at(2.55, _pointerShot(run, () => leo!));
  camera.at(4.4, () => run.camera.reset(duration: const Duration(milliseconds: 950)));

  await run.place(remotePoint(run.tester, const Offset(960, 540)));
  await run.until(0.5);
  leo = room.simulateJoin(
    run.locale.languageCode == 'zh' ? MockDemo.leo.zh : MockDemo.leo.en,
    platform: CollaborationPlatform.web,
  );
  circle = _GuestStroke(
    session.mockSharedAnnotations,
    leo,
    _ellipse(0.35, 0.425, 0.19, 0.15),
    4.6,
    1.1,
  );
  await run.until(4.5);
  await _drawOwn(
    run,
    session,
    _frame(const Rect.fromLTRB(0.19, 0.585, 0.52, 0.775)),
    travel: const Duration(milliseconds: 600),
    side: const Duration(milliseconds: 100),
  );
  await run.until(7.9);
}
