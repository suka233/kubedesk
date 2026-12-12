// Renders reference images of the display menu while the screen matches the
// window: everything usable, the matching paused while the tab shows the
// displays tiled or another display, and the list of displays with the names the
// other computer gave, their order and their marks. Each in both languages and
// both brightnesses. It only runs when KD_SHOT_DIR names a folder to write them
// to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a
// macOS one).
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeRemoteSession, FakeWindowControls;
import '_shot_support.dart';

MockRemoteSession _mac() => MockRemoteSession(
  options: const MockOptions.test(remoteVirtualDisplays: true),
  sessionId: 'shot-1',
  peerId: '482 113 906',
  peerName: 'Design MacBook',
  peerPlatform: DevicePlatform.macos,
);

/// The displays of a desk as the host lists them: not in the order they are
/// arranged in, two of one name, the screen of the match and a virtual display.
const _desk = [
  RemoteDisplay(
    id: 7,
    name: 'DELL U2720Q',
    width: 2560,
    height: 1440,
    x: 1512,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 1,
    name: 'Built-in Retina Display',
    width: 3024,
    height: 1964,
    primary: true,
    scale: 2,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 9,
    name: 'DELL U2720Q',
    width: 2560,
    height: 1440,
    x: 4072,
    kind: RemoteDisplayKind.physical,
  ),
  RemoteDisplay(
    id: 12,
    name: 'Window Match',
    width: 1456,
    height: 900,
    x: 6632,
    isVirtual: true,
    kind: RemoteDisplayKind.windowMatch,
  ),
  RemoteDisplay(
    id: 13,
    name: 'Virtual Display',
    width: 1920,
    height: 1080,
    x: 8088,
    isVirtual: true,
    kind: RemoteDisplayKind.remoteVirtual,
    virtualOrdinal: 2,
  ),
];

/// A session of a host with several displays at once that only lists them.
class _DeskSession extends FakeRemoteSession implements SessionDisplayAccess {
  _DeskSession() : super(displays: _desk);

  @override
  bool get supportsMultipleDisplays => true;
  @override
  bool get canAddVirtualDisplay => false;
  @override
  Stream<bool> get virtualDisplayAvailabilityChanges => const Stream.empty();
  @override
  List<int> get subscribedDisplayIds => [1];
  @override
  Stream<List<int>> get displaySubscriptionChanges => const Stream.empty();
  @override
  Future<void> subscribeDisplays(List<int> displayIds) async {}
  @override
  int? textureIdForDisplay(int displayId) => null;
  @override
  Stream<Map<int, int>> get displayTextureChanges => const Stream.empty();
  @override
  Stream<ui.Image>? framesForDisplay(int displayId) => null;
  @override
  ui.Image? latestFrameForDisplay(int displayId) => null;
  @override
  Stream<DisplayStreamFailure> get displayFailures => const Stream.empty();
  @override
  Stream<int> get displayRecoveries => const Stream.empty();
  @override
  Future<int> addVirtualDisplay({required int width, required int height}) =>
      throw UnimplementedError();
  @override
  Future<void> removeVirtualDisplay(int displayId) => throw UnimplementedError();
  @override
  void sendMouseMoveToDisplay(int displayId, double x, double y) {}
}

Future<void> _pump(
  WidgetTester tester,
  RemoteSession session, {
  required Brightness brightness,
  required Locale locale,
  Size size = const Size(1100, 720),
}) async {
  shotSize(tester, size);
  // The screen this window is on, as the "this screen" resolution tells.
  tester.view.display.size = const Size(3024, 1964);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
}

/// Turns the matching on from the menu. The press closes the menu; it is opened
/// again.
Future<void> _matchOn(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('match-window-switch')));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _openDisplayMenu(tester);
}

Future<void> _pick(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadShotFonts);

  for (final (name, locale) in const [('en', Locale('en')), ('zh', Locale('zh'))]) {
    for (final brightness in Brightness.values) {
      final look = '$name-${brightness.name}';

      testWidgets('menu while matching, everything usable ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _openDisplayMenu(tester);
        await _matchOn(tester);
        await saveShot(tester, 'match-menu-on-$look');
      }, skip: !canShoot);

      testWidgets('menu while matching, paused while tiled ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _openDisplayMenu(tester);
        await _matchOn(tester);
        await _pick(tester, 'display-menu-tiled');
        await _openDisplayMenu(tester);
        await saveShot(tester, 'match-menu-tiled-$look');
      }, skip: !canShoot);

      testWidgets('menu while matching, paused while another display is shown ($look)', (
        tester,
      ) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _openDisplayMenu(tester);
        await _matchOn(tester);
        await _pick(tester, 'display-item-2');
        await _openDisplayMenu(tester);
        await saveShot(tester, 'match-menu-other-$look');
      }, skip: !canShoot);

      testWidgets('list of displays: names, order and marks ($look)', (tester) async {
        final s = _DeskSession();
        s.frame = await tester.runAsync(() => createTestImage(width: 16, height: 9));
        await s.selectDisplay(1);
        await _pump(
          tester,
          s,
          brightness: brightness,
          locale: locale,
          size: const Size(1100, 640),
        );
        await _openDisplayMenu(tester);
        await saveShot(tester, 'display-names-$look');
      }, skip: !canShoot);
    }
  }
}
