// Renders reference images of a voice call of several people as the controller sees
// it: the toolbar button that invites to join, the call with the roster, the avatars
// with their halo and microphone badge, the line about being muted by the computer,
// and the still marks that stand in for the moving ones when fewer animations are
// asked for. It only runs when KD_SHOT_DIR names a folder to write them to, and needs
// a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/collaboration/_collab_harness.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '../features/voice_group/_group_harness.dart';
import '_shot_support.dart';

const _window = Size(1100, 420);
const _tall = Size(1100, 720);

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// The scene of one shot: the page, its people and the voice call.
class _Scene {
  _Scene(this.tester, this.session, this.voice, this.ids);

  final WidgetTester tester;
  final CollabSession session;
  final GroupVoiceClient voice;

  /// Mia, Ben, Ada and Noah.
  final List<int> ids;
}

Future<_Scene> _open(
  WidgetTester tester,
  Brightness brightness,
  String language, {
  Size size = _window,
}) async {
  final session = CollabSession();
  final ids = [
    for (final (name, platform) in [
      ('Mia Chen', CollaborationPlatform.windows),
      ('林悦', CollaborationPlatform.macos),
      ('Ben Okafor', CollaborationPlatform.web),
      ('Noah Fischer', CollaborationPlatform.linux),
    ])
      session.mockCollaboration.simulateJoin(name, platform: platform),
  ];
  final client = GroupVoiceClient(session);
  shotSize(tester, size);
  CollaborationLive.of(session);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session, voice: client),
      ),
      brightness: brightness,
      locale: Locale(language),
    ),
  );
  addTearDown(session.close);
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _Scene(tester, session, client, ids);
}

/// What the people are doing in the call: Mia talks, Ben is muted, Ada listens.
void _fill(_Scene s) {
  s.session.mockCollaboration
    ..simulateVoiceJoin(s.ids[0])
    ..simulateVoiceJoin(s.ids[1])
    ..simulateVoiceJoin(s.ids[2])
    ..simulateVoiceMute(s.ids[1], true)
    ..simulateVoiceLevel(s.ids[0], 0.08);
}

/// Lets the animations run to the middle of a breath, then draws.
Future<void> _midBreath(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 550));
}

/// Writes the part of the frame inside [rect] (in logical pixels) at three times the
/// size, as `$shotDir/[name].png`.
Future<void> _saveCrop(WidgetTester tester, String name, Rect rect) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
    const scale = 3.0;
    final image = await boundary.toImage(pixelRatio: scale);
    final source = Rect.fromLTRB(
      rect.left * scale,
      rect.top * scale,
      rect.right * scale,
      rect.bottom * scale,
    );
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      source,
      Rect.fromLTWH(0, 0, source.width, source.height),
      ui.Paint(),
    );
    final cropped = await recorder.endRecording().toImage(
      source.width.round(),
      source.height.round(),
    );
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    File('$shotDir/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Rect _around(WidgetTester tester, Finder finder, {double pad = 10}) =>
    tester.getRect(finder.first).inflate(pad);

/// The roster, from its first row to the voice part.
Rect _panelRect(WidgetTester tester) => tester
    .getRect(find.byKey(const ValueKey('collab-row-1')))
    .expandToInclude(tester.getRect(find.byKey(const ValueKey('voice-panel-section'))))
    .inflate(6);

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('collab-button')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the join button of the toolbar ($name)', (tester) async {
      final s = await _open(tester, brightness, language);
      _fill(s);
      await _midBreath(tester);
      await saveShot(tester, 'voice-join-window-$name');
      await _saveCrop(
        tester,
        'voice-join-$name',
        _around(tester, find.byType(SessionToolbar), pad: 6),
      );
      // Nobody talks: the bars stand still.
      s.session.mockCollaboration.simulateVoiceLevel(s.ids[0], 0.001);
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-join-quiet-$name',
        _around(tester, find.byType(SessionToolbar), pad: 6),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, skip: !canShoot);

    testWidgets('in the call, with the roster ($name)', (tester) async {
      final s = await _open(tester, brightness, language, size: _tall);
      _fill(s);
      await _midBreath(tester);
      await tester.tap(find.byKey(const ValueKey('voice-toolbar-join')));
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-call-toolbar-$name',
        _around(tester, find.byType(SessionToolbar), pad: 6),
      );
      await _openPanel(tester);
      await _midBreath(tester);
      await saveShot(tester, 'voice-joined-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, skip: !canShoot);

    testWidgets('the avatars close up ($name)', (tester) async {
      // Ben talks, 林悦 is muted, Mia operates and is quiet.
      var s = await _open(tester, brightness, language, size: _tall);
      _fill(s);
      s.session.mockCollaboration
        ..simulateVoiceLevel(s.ids[0], 0.001)
        ..simulateVoiceLevel(s.ids[2], 0.08)
        ..simulateHolder(s.ids[0]);
      await _midBreath(tester);
      await tester.tap(find.byKey(const ValueKey('voice-toolbar-join')));
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-avatars-toolbar-$name',
        _around(tester, find.byKey(const ValueKey('collab-button')), pad: 8),
      );
      await _openPanel(tester);
      await _midBreath(tester);
      await _saveCrop(tester, 'voice-avatars-panel-$name', _panelRect(tester));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));

      // Mia talks while she operates: the halo goes round her ring.
      s = await _open(tester, brightness, language, size: _tall);
      _fill(s);
      s.session.mockCollaboration
        ..simulateVoiceMute(s.ids[1], true)
        ..simulateVoiceMute(s.ids[2], true)
        ..simulateHolder(s.ids[0]);
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-avatars-operator-$name',
        _around(tester, find.byKey(const ValueKey('collab-button')), pad: 8),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));

      // The operator is muted: the badge goes to the other corner.
      s = await _open(tester, brightness, language, size: _tall);
      _fill(s);
      s.session.mockCollaboration
        ..simulateVoiceMute(s.ids[0], true)
        ..simulateHolder(s.ids[0]);
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-avatars-operator-muted-$name',
        _around(tester, find.byKey(const ValueKey('collab-button')), pad: 8),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, skip: !canShoot);

    testWidgets('the line about being muted by the computer ($name)', (tester) async {
      final s = await _open(tester, brightness, language);
      _fill(s);
      await _midBreath(tester);
      await tester.tap(find.byKey(const ValueKey('voice-toolbar-join')));
      await _midBreath(tester);
      s.session.mockCollaboration.simulateVoiceMute(s.session.selfId, true, byHost: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'voice-muted-by-computer-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    }, skip: !canShoot);

    testWidgets('the badge in the corner, with the toolbar there and tucked away ($name)', (
      tester,
    ) async {
      final s = await _open(tester, brightness, language);
      _fill(s);
      await _midBreath(tester);
      await tester.tap(find.byKey(const ValueKey('voice-toolbar-join')));
      await _midBreath(tester);
      // The toolbar has the call: the corner is empty.
      await saveShot(tester, 'voice-badge-toolbar-shown-$name');
      expect(find.byKey(const ValueKey('session-voice-badge')), findsNothing);

      // Tucked away, the corner says it, with the microphone state after a comma.
      s.session.mockCollaboration.simulateVoiceMute(s.session.selfId, true);
      SessionViewState.of(s.session)
        ..toolbarPinned = false
        ..toolbarCollapsed = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('session-voice-badge')), findsOneWidget);
      await saveShot(tester, 'voice-badge-toolbar-tucked-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    }, skip: !canShoot);

    testWidgets('fewer animations: still marks ($name)', (tester) async {
      calmMotionForTest(tester);
      final s = await _open(tester, brightness, language, size: _tall);
      _fill(s);
      s.session.mockCollaboration.simulateHolder(s.ids[0]);
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-calm-join-$name',
        _around(tester, find.byType(SessionToolbar), pad: 6),
      );
      await tester.tap(find.byKey(const ValueKey('voice-toolbar-join')));
      await _midBreath(tester);
      await _saveCrop(
        tester,
        'voice-calm-avatars-toolbar-$name',
        _around(tester, find.byKey(const ValueKey('collab-button')), pad: 8),
      );
      await _openPanel(tester);
      await _midBreath(tester);
      await _saveCrop(tester, 'voice-calm-panel-$name', _panelRect(tester));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, skip: !canShoot);
  }
}
