import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../support/harness.dart';

/// The centre of the picture on a 390 x 844 phone: remote (960, 540).
const _centre = Offset(195, 422);

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
}) async {
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 'prefs-1',
    peerId: 'office-pc',
    peerName: 'Office PC',
  );
  addTearDown(session.close);
  resetSessionCoach();
  final prefs = MobilePrefs();
  await prefs.setTouchMode(TouchMode.touchpad);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    settings: settings,
    size: size,
    textScale: textScale,
    prefs: prefs,
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  return session;
}

RemoteSurface _surface(WidgetTester tester) =>
    tester.widget<RemoteSurface>(find.byType(RemoteSurface));

List<String> _inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

Future<void> _tap(WidgetTester tester, Offset p) async {
  final g = await tester.startGesture(p);
  await tester.pump(const Duration(milliseconds: 60));
  await g.up();
  await tester.pump();
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, Finder item) async {
  await tester.dragUntilVisible(item, find.byType(ListView).first, const Offset(0, -80));
  await tester.pumpAndSettle();
}

Switch _switchOf(WidgetTester tester, String key) => tester.widget<Switch>(
  find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Switch)),
);

void main() {
  setUp(resetSessionCoach);

  group('the starting picture scale', () {
    RemoteViewController view({DisplayScale scale = DisplayScale.fit}) =>
        RemoteViewController(initialScale: scale)
          ..configure(viewport: const Size(400, 800), remote: const Size(1920, 1080));

    test('fit shows the whole picture', () {
      expect(view().zoom, 1);
    });

    test('stretching counts as fitting, a phone keeps the aspect ratio', () {
      expect(view(scale: DisplayScale.stretch).zoom, 1);
    });

    test('original size is one remote pixel per screen pixel', () {
      final v = view(scale: DisplayScale.original);
      expect(v.scale, closeTo(1, 1e-9));
      expect(v.zoom, greaterThan(1));
      expect(v.pan, Offset.zero);
    });

    test('a new display size starts from the choice again, turning the phone does not', () {
      final v = view(scale: DisplayScale.original);
      v.zoomBy(0.5, const Offset(200, 400));
      final changed = v.zoom;
      v.configure(viewport: const Size(800, 400), remote: const Size(1920, 1080));
      expect(v.zoom, closeTo(changed, 1.0));
      v.configure(viewport: const Size(800, 400), remote: const Size(1280, 720));
      expect(v.scale, closeTo(1, 1e-9));
    });
  });

  group('a new session starts from the display preferences', () {
    testWidgets('the defaults: fitted, cursor drawn, buttons as pressed', (tester) async {
      final s = await _pump(tester);
      expect(_surface(tester).view.zoom, 1);
      expect(_surface(tester).showRemoteCursor, isTrue);
      await _tap(tester, _centre);
      expect(_inputs(s), ['button left down', 'button left up']);
    });

    testWidgets('original size', (tester) async {
      await _pump(
        tester,
        settings: const AppSettings(
          serverAddress: kTestServer,
          defaultScale: DisplayScale.original,
        ),
      );
      expect(_surface(tester).view.zoom, greaterThan(1));
      expect(_surface(tester).view.scale, closeTo(1, 0.01));
    });

    testWidgets('stretch is shown fitted', (tester) async {
      await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, defaultScale: DisplayScale.stretch),
      );
      expect(_surface(tester).view.zoom, 1);
    });

    testWidgets('the remote cursor is not drawn when it is switched off', (tester) async {
      await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, showRemoteCursor: false),
      );
      expect(_surface(tester).showRemoteCursor, isFalse);
    });

    testWidgets('swapped buttons: a tap is a right click, a long press lifted a left click', (
      tester,
    ) async {
      final s = await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, swapMouseButtons: true),
      );
      await _tap(tester, _centre);
      expect(_inputs(s), ['button right down', 'button right up']);
      final before = _inputs(s).length;
      final hold = await tester.startGesture(_centre);
      await tester.pump(const Duration(milliseconds: 400));
      await hold.up();
      await tester.pump();
      expect(_inputs(s).skip(before), ['button left down', 'button left up']);
    });
  });

  group('the options sheet changes only this session', () {
    testWidgets('the cursor switch', (tester) async {
      await _pump(tester);
      await _openMore(tester);
      expect(_switchOf(tester, 'session-pref-cursor').value, isTrue);
      await tester.tap(find.text('Show cursor'));
      await tester.pumpAndSettle();
      expect(_switchOf(tester, 'session-pref-cursor').value, isFalse);
      // In touchpad mode the hint says what is lost.
      expect(find.textContaining('where a click lands'), findsOneWidget);
      expect(SettingsController.instance.value.showRemoteCursor, isTrue);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(_surface(tester).showRemoteCursor, isFalse);
    });

    testWidgets('the swap switch exchanges the buttons from then on', (tester) async {
      final s = await _pump(tester);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Swap mouse buttons'));
      expect(_switchOf(tester, 'session-pref-swap').value, isFalse);
      await tester.tap(find.text('Swap mouse buttons'));
      await tester.pumpAndSettle();
      expect(_switchOf(tester, 'session-pref-swap').value, isTrue);
      expect(SettingsController.instance.value.swapMouseButtons, isFalse);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await _tap(tester, _centre);
      expect(_inputs(s), ['button right down', 'button right up']);
    });

    testWidgets('settings changed later leave a running session alone', (tester) async {
      final s = await _pump(tester);
      await SettingsController.instance.update(
        (v) => v.copyWith(
          defaultScale: DisplayScale.original,
          showRemoteCursor: false,
          swapMouseButtons: true,
        ),
      );
      await tester.pump();
      expect(_surface(tester).showRemoteCursor, isTrue);
      expect(_surface(tester).view.zoom, 1);
      await _tap(tester, _centre);
      expect(_inputs(s), ['button left down', 'button left up']);
    });

    testWidgets('the swap row is off, with the reason, while the other side grants no input', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.input));
      await tester.pump();
      await _openMore(tester);
      await _scrollTo(tester, find.text('Swap mouse buttons'));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session-pref-swap')),
          matching: find.text('Not allowed by the other side'),
        ),
        findsOneWidget,
      );
      expect(_switchOf(tester, 'session-pref-swap').onChanged, isNull);
    });
  });

  group('swapping at the sink', () {
    test('a button pressed before the switch is released as the one that went down', () {
      final log = <String>[];
      var swapped = false;
      final sink = SwappingMouseSink(_RecordingSink(log), () => swapped);
      sink.button(MouseButton.left, true);
      swapped = true;
      sink.button(MouseButton.left, false);
      sink.button(MouseButton.right, true);
      sink.button(MouseButton.right, false);
      expect(log, ['left down', 'left up', 'left down', 'left up']);
    });

    test('other buttons and movement pass through', () {
      final log = <String>[];
      final sink = SwappingMouseSink(_RecordingSink(log), () => true);
      sink.button(MouseButton.middle, true);
      sink.moveTo(const Offset(1, 2));
      expect(log, ['middle down', 'move 1.0,2.0']);
    });
  });

  for (final (name, size, scale) in [
    ('small phone, zh', kSmallPhone, 1.0),
    ('small phone, zh, large text', kSmallPhone, 1.3),
  ]) {
    testWidgets('the new rows fit a $name', (tester) async {
      await _pump(
        tester,
        size: size,
        textScale: scale,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await _scrollTo(tester, find.text('显示光标'));
      expect(tester.takeException(), isNull);
      await _scrollTo(tester, find.text('交换鼠标左右键'));
      expect(tester.takeException(), isNull);
    });
  }
}

class _RecordingSink implements MouseSink {
  _RecordingSink(this.log);

  final List<String> log;

  @override
  void moveTo(Offset remote) => log.add('move ${remote.dx},${remote.dy}');
  @override
  void button(MouseButton button, bool down) => log.add('${button.name} ${down ? 'down' : 'up'}');
  @override
  void wheel(double dx, double dy) => log.add('wheel');
  @override
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) =>
      log.add('scroll');
}
