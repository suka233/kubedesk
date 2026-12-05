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

/// Scenes for the website slot `collaboration`.
void registerCollaborationScenes() {
  mediaScene(
    'collaboration',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 8 / 7,
      fps: 15,
      duration: Duration(seconds: 14),
      posterAt: Duration(milliseconds: 13000),
    ),
    (run) async => _collaboration(run),
  );
  mediaScene(
    'collaboration-camera',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 8 / 7,
      fps: 30,
      duration: Duration(milliseconds: 7500),
      posterAt: Duration(milliseconds: 1450),
      fixedPointerSize: true,
    ),
    _collaborationCamera,
  );
}

/// A point on the first display, as fractions of its width and height.
CollaborationPoint _at(double x, double y) => CollaborationPoint(displayId: 1, x: x, y: y);

/// Where the second person's pointer is [seconds] into the scene, moving between
/// the places they look at; null before they have a pointer.
CollaborationPoint? _pointerAt(double seconds) {
  const path = <(double, double, double)>[
    (1.5, 0.78, 0.18),
    (2.3, 0.36, 0.36),
    (3.0, 0.30, 0.44),
    (3.7, 0.43, 0.38),
    (4.4, 0.47, 0.34),
  ];
  if (seconds < path.first.$1 || seconds > path.last.$1) return null;
  for (var i = 1; i < path.length; i++) {
    if (seconds <= path[i].$1) {
      final a = path[i - 1];
      final b = path[i];
      final t = Curves.easeInOut.transform((seconds - a.$1) / (b.$1 - a.$1));
      return _at(a.$2 + (b.$2 - a.$2) * t, a.$3 + (b.$3 - a.$3) * t);
    }
  }
  return null;
}

/// Where the operator's cursor is [seconds] into the scene.
CollaborationPoint? _operatorAt(double seconds) {
  const path = <(double, double, double)>[
    (6.6, 0.36, 0.40),
    (7.4, 0.22, 0.42),
    (8.3, 0.30, 0.50),
    (12.0, 0.30, 0.50),
  ];
  if (seconds < path.first.$1) return null;
  for (var i = 1; i < path.length; i++) {
    if (seconds <= path[i].$1) {
      final a = path[i - 1];
      final b = path[i];
      final t = Curves.easeInOut.transform((seconds - a.$1) / (b.$1 - a.$1));
      return _at(a.$2 + (b.$2 - a.$2) * t, a.$3 + (b.$3 - a.$3) * t);
    }
  }
  return _at(path.last.$2, path.last.$3);
}

List<AnnotationPoint> _ellipse(double cx, double cy, double rx, double ry, {int steps = 36}) => [
  for (var i = 0; i <= steps; i++)
    AnnotationPoint(
      cx + rx * math.cos(i / steps * 2 * math.pi - math.pi * 0.6),
      cy + ry * math.sin(i / steps * 2 * math.pi - math.pi * 0.6),
    ),
];

Future<MockRemoteSession> _openCollaboration(
  MediaRecorder run, {
  bool stage = false,
  int rasterScale = 1,
}) async {
  final client = await run.startClient(DevicePlatform.macos, rasterScale: rasterScale);
  final size = stage ? _CollaborationStage.windowSize : kLaptopWindow;
  final home = await desktopShell(client, size);
  await mountDesktop(run, stage ? _CollaborationStage(child: home) : home);

  // The session is already open when the recording starts.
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

Future<void> _collaboration(MediaRecorder run) async {
  final chinese = run.locale.languageCode == 'zh';
  final session = await _openCollaboration(run);
  final room = session.mockCollaboration;
  final ink = session.mockSharedAnnotations;
  final me = room.state.selfId!;
  room.simulateHolder(me);

  // The second person's pointer and, once they operate, the real cursor are
  // moved by the clock of the recording.
  int? leo;
  var leoOperates = false;
  run.beforeFrame = () {
    session.debugRenderFrame();
    final seconds = run.elapsed.inMilliseconds / 1000;
    if (leo case final person?) {
      if (!leoOperates) {
        room.simulatePointer(person, _pointerAt(seconds));
      } else if (_operatorAt(seconds) case final point?) {
        room.simulateHolderPosition(point);
        session.simulateRemoteCursorMove(Offset(point.x * 1920, point.y * 1080));
      }
    }
  };
  Future<void> until(double seconds) async {
    final left = Duration(milliseconds: (seconds * 1000).round()) - run.elapsed;
    if (left > Duration.zero) await run.wait(left);
  }

  final desktop = DemoLayout(const Size(1920, 1080), DevicePlatform.windows, 0);
  Offset onScreen(Offset remote) => remotePoint(run.tester, remote);
  Offset onDisplay(double x, double y) => onScreen(Offset(x * 1920, y * 1080));
  await run.place(onScreen(const Offset(960, 540)));
  await until(0.6);

  // The second person comes in: a notice, and their avatar in the toolbar.
  leo = room.simulateJoin(
    chinese ? MockDemo.leo.zh : MockDemo.leo.en,
    platform: CollaborationPlatform.web,
  );
  await until(2.3);
  expect(room.state.participants.length, 3);

  // The viewer is operating and picks a file while the other looks on.
  await run.clickAtPoint(
    onScreen(desktop.fileTile(1).center),
    travel: const Duration(milliseconds: 800),
  );
  await until(4.5);

  // The second person asks for control; the viewer allows it.
  room.simulateControlRequest(leo);
  await until(5.4);
  await run.clickOn(find.byKey(ValueKey('collab-request-allow-$leo')));
  await until(6.6);
  expect(room.state.holderId, leo);
  leoOperates = true;
  await until(8.3);

  // The operator marks the picture; everybody sees it with their name.
  final style = AnnotationStyle(
    tool: AnnotationTool.pen,
    rgba: participantInkRgba(room.state.byId(leo)!.colorIndex),
    widthPx: 7,
  );
  final circle = _ellipse(0.35, 0.425, 0.19, 0.15);
  final stroke = ink.simulateStart(leo, displayId: 1, style: style, point: circle.first);
  var drawn = 1;
  await run.animate(const Duration(milliseconds: 1400), (t) {
    final to = (circle.length * t).ceil().clamp(1, circle.length);
    if (to > drawn) {
      ink.simulatePoints(leo!, stroke, circle.sublist(drawn, to));
      drawn = to;
    }
  });
  ink.simulateEnd(leo, stroke);
  await until(10.0);

  // The viewer adds a mark of their own with the annotation tool.
  await run.clickOn(find.byKey(const ValueKey('annotate-toolbar-button')));
  await run.wait(const Duration(milliseconds: 500));
  final mine = AnnotationLive.of(session)!;
  // A frame around the row of cards, drawn in short steps along its sides.
  const corners = [
    Offset(0.19, 0.585),
    Offset(0.52, 0.585),
    Offset(0.52, 0.775),
    Offset(0.19, 0.775),
    Offset(0.19, 0.585),
  ];
  final outline = [
    for (var side = 0; side < corners.length - 1; side++)
      for (var step = (side == 0 ? 0 : 1); step <= 2; step++)
        Offset.lerp(corners[side], corners[side + 1], step / 2)!,
  ];
  await run.moveToPoint(onDisplay(outline.first.dx, outline.first.dy));
  mine.beginStroke(outline.first);
  for (final point in outline.skip(1)) {
    await run.moveToPoint(
      onDisplay(point.dx, point.dy),
      duration: const Duration(milliseconds: 110),
      bend: 0,
    );
    mine.extendStroke(point);
  }
  mine.endStroke();
  await until(14.0);
}

Future<void> _collaborationCamera(MediaRecorder run) async {
  final session = await _openCollaboration(run, stage: true, rasterScale: 2);
  final room = session.mockCollaboration;
  final ink = session.mockSharedAnnotations;
  room.simulateHolder(room.state.selfId!);
  int? guest;
  run.beforeFrame = () {
    session.debugRenderFrame();
    if (guest case final id?) {
      room.simulatePointer(id, _pointerAt(run.elapsed.inMicroseconds / 1000000 - 0.65));
    }
  };

  await run.place(remotePoint(run.tester, const Offset(960, 540)));
  await run.wait(const Duration(milliseconds: 550));
  final person = guest = room.simulateJoin(
    run.locale.languageCode == 'zh' ? MockDemo.leo.zh : MockDemo.leo.en,
    platform: CollaborationPlatform.web,
  );
  final notice = find.byType(CollaborationToasts);
  final avatars = find.byType(CollaborationButton);
  run.camera.focusRect(
    () => run.tester.getRect(notice).expandToInclude(run.tester.getRect(avatars)),
    zoom: 2.45,
    duration: const Duration(milliseconds: 850),
    dim: 0.32,
    vignette: 0.11,
    blur: 2,
  );
  await run.wait(const Duration(milliseconds: 1500));
  expect(room.state.participants.length, 3);

  final pointer = find.byKey(ValueKey('collab-pointer-$person'));
  final flag = find.descendant(of: pointer, matching: find.byType(NameFlag));
  run.camera.focusRect(
    () {
      if (pointer.evaluate().isEmpty) return null;
      final arrow = run.tester.getTopLeft(pointer) & const Size(15, 22);
      return flag.evaluate().isEmpty ? arrow : arrow.expandToInclude(run.tester.getRect(flag));
    },
    zoom: 2.45,
    duration: const Duration(milliseconds: 550),
    dim: 0.22,
    vignette: 0.08,
    blur: 1.5,
  );
  const screen = Size(1920, 1080);
  final desktop = DemoLayout(screen, DevicePlatform.windows, 0);
  await run.wait(const Duration(milliseconds: 1050));
  await run.clickAtPoint(
    remotePoint(run.tester, desktop.fileTile(1).center),
    travel: const Duration(milliseconds: 650),
  );
  await run.wait(const Duration(milliseconds: 750));
  run.camera.reset(duration: const Duration(milliseconds: 900));

  final style = AnnotationStyle(
    tool: AnnotationTool.pen,
    rgba: participantInkRgba(room.state.byId(person)!.colorIndex),
    widthPx: 7,
  );
  final circle = _ellipse(0.35, 0.425, 0.19, 0.15);
  final stroke = ink.simulateStart(person, displayId: 1, style: style, point: circle.first);
  var drawn = 1;
  await run.animate(const Duration(milliseconds: 1150), (progress) {
    final to = (circle.length * progress).ceil().clamp(1, circle.length);
    if (to > drawn) {
      ink.simulatePoints(person, stroke, circle.sublist(drawn, to));
      drawn = to;
    }
  });
  ink.simulateEnd(person, stroke);
}

class _CollaborationStage extends StatelessWidget {
  const _CollaborationStage({required this.child});

  static const _margin = EdgeInsets.symmetric(horizontal: 32, vertical: 28);
  static final windowSize = _margin.deflateSize(kLaptopWindow);
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: Theme.of(context).brightness == Brightness.dark
            ? const [Color(0xFF243250), Color(0xFF131829)]
            : const [Color(0xFFDBE5FA), Color(0xFFBDC9EC)],
      ),
    ),
    child: Padding(
      padding: _margin,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: BorderRadius.all(Radius.circular(12)),
          boxShadow: [BoxShadow(color: Color(0x55101828), blurRadius: 32, offset: Offset(0, 12))],
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(12)),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(size: windowSize),
            child: child,
          ),
        ),
      ),
    ),
  );
}
