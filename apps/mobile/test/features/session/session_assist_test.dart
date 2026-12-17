import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

/// Mock session that remembers the power actions it was asked for.
class _SpySession extends MockRemoteSession {
  _SpySession({super.peerPlatform = DevicePlatform.windows})
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 'assist',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  final List<(RemotePowerAction, bool)> powered = [];

  /// `(enabled, blockLocalInput)` of every privacy call.
  final List<(bool, bool)> privacyCalls = [];

  @override
  Future<void> setPrivacy({required bool enabled, bool blockLocalInput = false}) {
    privacyCalls.add((enabled, blockLocalInput));
    return super.setPrivacy(enabled: enabled, blockLocalInput: blockLocalInput);
  }

  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) {
    powered.add((action, reconnect));
    return super.power(action, reconnect: reconnect);
  }
}

/// A session without an assistance adapter, forwarding to a mock.
class _PlainSession implements RemoteSession {
  _PlainSession(this._m);

  final MockRemoteSession _m;

  @override
  bool get peerCanBeSecondScreen => _m.peerCanBeSecondScreen;
  @override
  Stream<bool> get peerSecondScreenChanges => _m.peerSecondScreenChanges;
  @override
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side}) =>
      _m.setPeerAlsoSecondScreen(on, side: side);

  @override
  String get sessionId => _m.sessionId;
  @override
  String get peerId => _m.peerId;
  @override
  String get peerName => _m.peerName;
  @override
  DevicePlatform get peerPlatform => _m.peerPlatform;
  @override
  String get sas => _m.sas;
  @override
  bool get passwordSaved => _m.passwordSaved;
  @override
  Stream<SessionState> get state => _m.state;
  @override
  SessionState get currentState => _m.currentState;
  @override
  Stream<SessionStats> get stats => _m.stats;
  @override
  SessionStats get currentStats => _m.currentStats;
  @override
  Stream<List<RemoteDisplay>> get displays => _m.displays;
  @override
  List<RemoteDisplay> get currentDisplays => _m.currentDisplays;
  @override
  int? get activeDisplayId => _m.activeDisplayId;
  @override
  Stream<int?> get activeDisplayChanges => _m.activeDisplayChanges;
  @override
  int? get textureId => _m.textureId;
  @override
  Stream<ui.Image>? get frames => _m.frames;
  @override
  ui.Image? get latestFrame => _m.latestFrame;
  @override
  Stream<RemoteCursor> get cursor => _m.cursor;
  @override
  RemoteCursor get currentCursor => _m.currentCursor;
  @override
  Future<void> selectDisplay(int displayId) => _m.selectDisplay(displayId);
  @override
  Future<void> setQuality(QualityPreset preset) => _m.setQuality(preset);
  @override
  QualityPreset get quality => _m.quality;
  @override
  Future<void> setViewOnly(bool viewOnly) => _m.setViewOnly(viewOnly);
  @override
  bool get viewOnly => _m.viewOnly;
  @override
  Stream<bool> get viewOnlyChanges => _m.viewOnlyChanges;
  @override
  KeyboardMode get keyboardMode => _m.keyboardMode;
  @override
  Future<void> setKeyboardMode(KeyboardMode mode) => _m.setKeyboardMode(mode);
  @override
  void sendMouseMove(double x, double y) => _m.sendMouseMove(x, y);
  @override
  void sendMouseButton(MouseButton button, bool down) => _m.sendMouseButton(button, down);
  @override
  void sendMouseWheel(double dx, double dy, {bool pixels = true}) =>
      _m.sendMouseWheel(dx, dy, pixels: pixels);

  @override
  void sendScroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) =>
      _m.sendScroll(dx, dy, phase: phase, momentum: momentum);
  @override
  void sendKey(int hidUsage, bool down, {String? character}) =>
      _m.sendKey(hidUsage, down, character: character);
  @override
  void sendText(String text) => _m.sendText(text);
  @override
  Future<void> sendCtrlAltDel() => _m.sendCtrlAltDel();
  @override
  Future<void> releaseAllKeys() => _m.releaseAllKeys();
  @override
  ClipboardSync get clipboard => _m.clipboard;
  @override
  FileTransfer get files => _m.files;
  @override
  Chat get chat => _m.chat;
  @override
  Future<void> close() => _m.close();
}

const _centre = Offset(195, 422);

Future<void> _pump(
  WidgetTester tester,
  RemoteSession session, {
  Size size = kPhone,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) async {
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    size: size,
    prefs: MobilePrefs(),
    settings: settings,
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
}

Future<void> _openMore(WidgetTester tester, {String tooltip = 'More'}) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
}

/// The audio volume slider (the pointer speed slider has another range).
Finder _volumeSlider() => find.byWidgetPredicate((w) => w is Slider && w.max == 1.0);

Future<void> _scrollTo(WidgetTester tester, Finder item) async {
  await tester.dragUntilVisible(item, find.byType(ListView).first, const Offset(0, -80));
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
}

/// Closes the options sheet by tapping the barrier above it.
Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tapAt(const Offset(195, 20));
  await tester.pumpAndSettle();
}

/// Camera access is granted per stream, never as a session permission.
final _sessionPermissions = SessionPermission.values.toSet()..remove(SessionPermission.camera);

Set<SessionPermission> _without(Iterable<SessionPermission> removed) =>
    _sessionPermissions.difference(removed.toSet());

void main() {
  setUp(resetSessionCoach);

  group('remote computer section', () {
    testWidgets('is absent for a session without an assistance adapter', (tester) async {
      final mock = _SpySession();
      await _pump(tester, _PlainSession(mock));
      await _openMore(tester);
      expect(find.text('Remote computer'), findsNothing);
      expect(find.text('Remote sound'), findsNothing);
      expect(find.text('Privacy mode'), findsNothing);
      // The rest of the sheet works as before.
      expect(find.text('View only'), findsOneWidget);
    });

    testWidgets('audio switch and volume reach the session', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Remote sound'));
      expect(_volumeSlider(), findsNothing);
      await tester.tap(find.text('Remote sound'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.audioEnabled, isTrue);
      expect(_volumeSlider(), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await tester.drag(_volumeSlider(), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(s.assistanceState.volume, lessThan(1));
      expect(s.assistanceState.audioEnabled, isTrue);

      await tester.tap(find.text('Remote sound'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.audioEnabled, isFalse);
      expect(_volumeSlider(), findsNothing);
    });

    testWidgets('audio is greyed out when the other side does not allow it', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(_without([SessionPermission.audio]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await _openMore(tester);
      await _scrollTo(tester, find.text('Remote sound'));
      expect(find.text('Not allowed by the other side'), findsWidgets);
      await tester.tap(find.text('Remote sound'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(s.assistanceState.audioEnabled, isFalse);
    });

    testWidgets('privacy mode turns on, shows a badge and remembers the lock option', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Privacy mode'));
      await tester.tap(find.text('Also lock their keyboard and mouse'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyEnabled, isTrue);
      expect(s.mockPrivacyBlocksInput, isTrue);

      // Changing the option while on applies it at once.
      await tester.tap(find.text('Also lock their keyboard and mouse'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyEnabled, isTrue);
      expect(s.mockPrivacyBlocksInput, isFalse);

      await _closeSheet(tester);
      expect(find.text('Privacy mode on'), findsOneWidget);

      await _openMore(tester);
      await _scrollTo(tester, find.text('Privacy mode'));
      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyEnabled, isFalse);
      await _closeSheet(tester);
      expect(find.text('Privacy mode on'), findsNothing);
    });

    testWidgets('the lock option shows what the session reports, also when it changes', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(tester, s);
      await s.setPrivacy(enabled: true, blockLocalInput: true);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Privacy mode'));
      bool locked() => tester.widget<Checkbox>(find.byType(Checkbox)).value ?? false;
      expect(locked(), isTrue);

      // The other change comes from outside the sheet and shows up at once.
      await s.setPrivacy(enabled: true, blockLocalInput: false);
      await tester.pump();
      expect(locked(), isFalse);

      await tester.tap(find.text('Also lock their keyboard and mouse'));
      await tester.pumpAndSettle();
      expect(s.privacyCalls.last, (true, true));
      expect(s.assistanceState.privacyBlocksInput, isTrue);
      expect(locked(), isTrue);
    });

    testWidgets('while privacy mode is off the choice is only kept, then sent when it is on', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Privacy mode'));
      await tester.tap(find.text('Also lock their keyboard and mouse'));
      await tester.pumpAndSettle();
      expect(s.privacyCalls, isEmpty);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);

      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.privacyCalls, [(true, true)]);
      expect(s.assistanceState.privacyBlocksInput, isTrue);

      // Switching off keeps the choice for the next time.
      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyEnabled, isFalse);
      expect(s.assistanceState.privacyBlocksInput, isFalse);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyBlocksInput, isTrue);
    });

    testWidgets('a computer without privacy mode says so and the switch stays off', (
      tester,
    ) async {
      final s = _SpySession(peerPlatform: DevicePlatform.linux);
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Privacy mode'));
      await tester.tap(find.text('Privacy mode'));
      await tester.pumpAndSettle();
      expect(s.assistanceState.privacyEnabled, isFalse);
      expect(find.text('The other computer does not support privacy mode.'), findsOneWidget);
      final toggle = tester.widget<Switch>(
        find.descendant(
          of: find.ancestor(of: find.text('Privacy mode'), matching: find.byType(InkWell)).first,
          matching: find.byType(Switch),
        ),
      );
      expect(toggle.value, isFalse);
    });

    testWidgets('power entries need a second confirmation before anything is sent', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      expect(find.text('Lock screen'), findsOneWidget);
      expect(find.text('Sign out'), findsOneWidget);
      expect(find.text('Restart'), findsOneWidget);

      // Cancelling sends nothing.
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(find.text('Sign out on Office PC?'), findsOneWidget);
      expect(s.powered, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(s.powered, isEmpty);

      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lock screen'));
      await tester.pumpAndSettle();
      expect(find.text('Lock the screen of Office PC?'), findsOneWidget);
      expect(find.text('Reconnect automatically after restart'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Lock screen'));
      await tester.pumpAndSettle();
      expect(s.powered, [(RemotePowerAction.lock, false)]);
      expect(find.text('Lock request sent'), findsOneWidget);
      // Both sheets are gone.
      expect(find.text('Session options'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('sign out is sent without reconnecting', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await tester.pumpAndSettle();
      expect(s.powered, [(RemotePowerAction.logout, false)]);
      expect(find.text('Sign-out request sent'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('restart reconnects by default, shows the waiting overlay and can be cancelled', (
      tester,
    ) async {
      final s = _SpySession();
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart'));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      // The waiting spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(s.powered, [(RemotePowerAction.restart, true)]);
      expect(find.text('Waiting for the other computer to restart…'), findsOneWidget);
      expect(find.text('Cancel and disconnect'), findsOneWidget);

      // Touches do not reach the frozen picture.
      await tester.tapAt(_centre);
      await tester.pump();
      expect(s.debugInputLog.where((l) => l != 'release-all'), isEmpty);

      await tester.tap(find.text('Cancel and disconnect'));
      await tester.pumpAndSettle();
      expect(s.isClosed, isTrue);
      gate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('the waiting overlay goes away when the computer is back', (tester) async {
      final s = _SpySession();
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await _pump(tester, s);
      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Waiting for the other computer to restart…'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Waiting for the other computer to restart…'), findsNothing);
      expect(s.isClosed, isFalse);
    });

    testWidgets('restart without reconnecting sends reconnect false', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      await tester.tap(find.text('Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reconnect automatically after restart'));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await tester.pumpAndSettle();
      expect(s.powered, [(RemotePowerAction.restart, false)]);
      expect(find.text('Waiting for the other computer to restart…'), findsNothing);
      expect(find.text('Restart request sent'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('a restart that never ends in a return shows why the session closed', (
      tester,
    ) async {
      final s = _SpySession();
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await _pump(tester, s);
      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await tester.pump();
      s.simulateRestartTimeout();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.textContaining('did not respond in time'), findsOneWidget);
      expect(find.text('Waiting for the other computer to restart…'), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('power is greyed out without the restart permission', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(_without([SessionPermission.restart]));
      await tester.pump();
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      await tester.tap(find.text('Power'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Lock screen'), findsNothing);
      expect(s.powered, isEmpty);
    });
  });

  group('view only', () {
    testWidgets('the switch can be turned on and off again', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      await _openMore(tester);
      final row = find.widgetWithText(KdNavRow, 'View only');
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(s.viewOnly, isTrue);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(s.viewOnly, isFalse);
    });
  });

  group('what the other side allows', () {
    testWidgets('no input permission: badge, greyed keyboard, no touch input, locked rows', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(_without([SessionPermission.input]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('The other side allows viewing only'), findsOneWidget);

      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.byTooltip('Hide keyboard'), findsNothing);

      final g = await tester.startGesture(_centre);
      await tester.pump(const Duration(milliseconds: 60));
      await g.up();
      await tester.pump();
      expect(s.debugInputLog.where((l) => l != 'release-all'), isEmpty);

      await tester.pump(const Duration(seconds: 5));
      await _openMore(tester);
      await tester.tap(find.text('View only'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(s.viewOnly, isFalse);
      await _scrollTo(tester, find.text('Send Ctrl+Alt+Del'));
      await tester.tap(find.text('Send Ctrl+Alt+Del'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(s.debugInputLog.where((l) => l != 'release-all'), isEmpty);
    });

    testWidgets('losing input while the keyboard is open closes it', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      s.simulatePermissions(_without([SessionPermission.input]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.testTextInput.isVisible, isFalse);
      // Granting it again brings the button back to life.
      s.simulatePermissions(_sessionPermissions);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
    });

    testWidgets('files, chat and clipboard rows are greyed out and do not open', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(
        _without([
          SessionPermission.fileRead,
          SessionPermission.fileWrite,
          SessionPermission.chat,
          SessionPermission.clipboardRead,
          SessionPermission.clipboardWrite,
        ]),
      );
      await tester.pump();
      await _openMore(tester);
      await _scrollTo(tester, find.text('File transfer'));
      expect(find.text('Not allowed by the other side'), findsNWidgets(3));
      await tester.tap(find.text('File transfer'), warnIfMissed: false);
      await tester.pumpAndSettle();
      // The sheet is still there: nothing was opened.
      expect(find.text('Session options'), findsOneWidget);
      await tester.tap(find.text('Chat'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Session options'), findsOneWidget);
    });

    testWidgets('one clipboard direction is enough to keep the row', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(_without([SessionPermission.clipboardWrite]));
      await tester.pump();
      await _openMore(tester);
      await _scrollTo(tester, find.text('Clipboard sync'));
      expect(find.text('Not allowed by the other side'), findsNothing);
    });

    testWidgets('a change made by the other side is announced', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      s.simulatePermissions(
        _without([SessionPermission.audio, SessionPermission.clipboardWrite]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text('The other side turned off: Write clipboard, Sound'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.textContaining('turned off'), findsNothing);

      s.simulatePermissions(_sessionPermissions);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('The other side turned on: Write clipboard, Sound'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a mandatory recording shows a red indicator', (tester) async {
      final s = _SpySession();
      await _pump(tester, s);
      expect(find.text('Recording'), findsNothing);
      s.simulateRecordingPolicy();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Recording'), findsOneWidget);
    });
  });

  group('look', () {
    testWidgets('360 wide, dark, Chinese: the new rows and sheets do not overflow', (
      tester,
    ) async {
      final s = _SpySession();
      await _pump(
        tester,
        s,
        size: const Size(360, 740),
        settings: const AppSettings(
          serverAddress: kTestServer,
          language: LanguageSetting.zh,
          theme: ThemeSetting.dark,
        ),
      );
      await _openMore(tester, tooltip: '更多');
      await _scrollTo(tester, find.text('远程声音'));
      await tester.tap(find.text('远程声音'));
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      await _scrollTo(tester, find.text('隐私模式'));
      await tester.tap(find.text('隐私模式'));
      await tester.pumpAndSettle();
      expect(find.text('同时锁定对方的键盘和鼠标'), findsOneWidget);
      await _scrollTo(tester, find.text('电源'));
      await tester.tap(find.text('电源'));
      await tester.pumpAndSettle();
      expect(find.text('锁屏'), findsOneWidget);
      await tester.tap(find.text('重启'));
      await tester.pumpAndSettle();
      expect(find.text('重启 Office PC？'), findsOneWidget);
      expect(find.text('重启后自动重新连接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('360 wide with large text: sheet, badges and waiting overlay fit', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final s = _SpySession();
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await _pump(tester, s, size: const Size(360, 740));
      await s.setPrivacy(enabled: true);
      s.simulateRecordingPolicy();
      s.simulatePermissions(_without([SessionPermission.input]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Privacy mode on'), findsOneWidget);
      expect(find.text('Recording'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await _openMore(tester);
      await _scrollTo(tester, find.text('Power'));
      expect(tester.takeException(), isNull);
      await _closeSheet(tester);
      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Waiting for the other computer to restart…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      gate.complete();
      await tester.pumpAndSettle();
    });
  });
}
