import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/remote_pointer.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_pointer_lock.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

class _GameSession extends FakeRemoteSession implements SessionGameModeAccess {
  @override
  final ValueNotifier<GameModeStatus> gameModeState = ValueNotifier(
    const GameModeStatus(supported: true, enabled: true, relativeMouseSupported: true),
  );

  @override
  int get nativeInputHandle => 42;

  @override
  Future<void> updateGameMode(bool enabled, int fps) async => _game(enabled: enabled);

  void _game({bool enabled = true, bool relativeMouse = true}) {
    gameModeState.value = GameModeStatus(
      supported: true,
      enabled: enabled,
      relativeMouseSupported: relativeMouse,
    );
  }
}

const _channel = MethodChannel('kubedesk/pointer-lock');
const _centre = Offset(500, 300);
const _a = 0x00070004;
const _z = 0x0007001d;
const _windows = TargetPlatformVariant({TargetPlatform.windows});
const _modifiers = [
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.altLeft,
  LogicalKeyboardKey.shiftLeft,
];

void main() {
  final calls = <MethodCall>[];
  Future<bool> Function()? acquire;
  late TestDefaultBinaryMessenger messenger;

  setUp(() {
    calls.clear();
    acquire = null;
    messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'lock' && acquire != null) return acquire!();
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
  });

  testWidgets(
    'requires game mode, negotiated relative mouse and a supported platform',
    (
      tester,
    ) async {
      final session = _GameSession().._game(enabled: false);
      expect(session.canLockPointer, isFalse);
      session._game(relativeMouse: false);
      expect(session.canLockPointer, isFalse);
      session._game();
      expect(session.canLockPointer, defaultTargetPlatform != TargetPlatform.linux);
      expect(session.pointerLockShortcutLabel, switch (defaultTargetPlatform) {
        TargetPlatform.windows => 'Ctrl+Alt+Shift+Z',
        TargetPlatform.macOS => '⌃⌥⇧Z',
        _ => '',
      });
      await session.lockPointer();
      expect(calls, isEmpty);
    },
    variant: TargetPlatformVariant.desktop(),
  );

  testWidgets(
    'consumes the shortcut down, repeat and up even after modifiers lift',
    (
      tester,
    ) async {
      final session = _GameSession();
      await pumpSession(tester, SessionPage(session: session));
      session.log.clear();

      for (final modifier in _modifiers) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
      await tester.pump();
      expect(session.pointerLocked.value, isTrue);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyZ);
      expect(calls.map((call) => call.method), ['lock']);
      for (final modifier in _modifiers.reversed) {
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
      expect(session.log.where((line) => line.startsWith('key $_z ')), isEmpty);

      for (final modifier in _modifiers) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      for (final modifier in _modifiers.reversed) {
        await tester.sendKeyUpEvent(modifier);
      }
      await tester.pump();
      expect(session.pointerLocked.value, isFalse);
      expect(calls.map((call) => call.method), ['lock', 'unlock']);
      expect(session.log.where((line) => line.startsWith('key $_z ')), isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      expect(session.log.where((line) => line.startsWith('key $_z ')), [
        'key $_z down',
        'key $_z up',
      ]);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.macOS}),
  );

  testWidgets('a late native lock reply cannot relock a window after it loses focus', (
    tester,
  ) async {
    final reply = Completer<bool>();
    acquire = () => reply.future;
    final session = _GameSession();
    final controls = FakeWindowControls();
    await pumpSession(tester, SessionPage(session: session), controls: controls);

    final pending = session.lockPointer();
    await tester.pump();
    final args = calls.single.arguments as Map;
    expect(args['inputHandle'], 42);
    expect(args['viewId'], tester.view.viewId);
    expect(args['left'], 0);
    expect(args['top'], closeTo(18.75, 0.01));
    expect(args['right'], 1000);
    expect(args['bottom'], closeTo(581.25, 0.01));
    controls.focusedValue.value = false;
    await tester.pump();
    reply.complete(true);
    await pending;
    expect(session.pointerLocked.value, isFalse);
    expect(calls.map((call) => call.method), ['lock', 'unlock']);
    expect((calls.last.arguments as Map)['requestId'], args['requestId']);
    await session.lockPointer();
    expect(calls, hasLength(2));
  }, variant: _windows);

  testWidgets('losing focus, game mode or relative mouse capability releases a held lock', (
    tester,
  ) async {
    final session = _GameSession();
    final controls = FakeWindowControls();
    await pumpSession(tester, SessionPage(session: session), controls: controls);

    await session.lockPointer();
    expect(session.pointerLocked.value, isTrue);
    controls.focusedValue.value = false;
    await tester.pump();
    expect(session.pointerLocked.value, isFalse);

    controls.focusedValue.value = true;
    await tester.pump();
    await session.lockPointer();
    expect(session.pointerLocked.value, isTrue);
    await session.updateGameMode(false, 0);
    expect(session.pointerLocked.value, isFalse);

    session._game();
    await session.lockPointer();
    expect(session.pointerLocked.value, isTrue);
    session._game(relativeMouse: false);
    expect(session.pointerLocked.value, isFalse);
    expect(calls.map((call) => call.method), [
      'lock',
      'unlock',
      'lock',
      'unlock',
      'lock',
      'unlock',
    ]);
  }, variant: _windows);

  testWidgets('tab switch and session close release the pointer', (tester) async {
    final session = _GameSession();
    final controls = FakeWindowControls();
    final tab = TabState(id: 'game', kind: TabKind.session, session: session);
    final page = SessionPage(session: session);
    await pumpSession(tester, page, tab: tab, controls: controls);
    await session.lockPointer();
    expect(session.pointerLocked.value, isTrue);
    await pumpSession(tester, page, tab: tab, controls: controls, tabActive: false);
    expect(session.pointerLocked.value, isFalse);
    await pumpSession(tester, page, tab: tab, controls: controls);
    await session.lockPointer();
    expect(session.pointerLocked.value, isTrue);
    await session.close();
    await tester.pump();
    expect(session.pointerLocked.value, isFalse);
    expect(calls.map((call) => call.method), ['lock', 'unlock', 'lock', 'unlock']);
  }, variant: _windows);

  testWidgets('resize updates the capture and a stale native release is ignored', (tester) async {
    final session = _GameSession();
    final page = SessionPage(session: session);
    await pumpSession(tester, page);
    await session.lockPointer();
    final oldRequest = (calls.single.arguments as Map)['requestId'] as int;
    await session.unlockPointer();
    await session.lockPointer();
    final newRequest = (calls.last.arguments as Map)['requestId'] as int;

    Future<void> nativeRelease(int request) => messenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('unlocked', request)),
      (_) {},
    );

    await nativeRelease(oldRequest);
    expect(session.pointerLocked.value, isTrue);
    await pumpSession(tester, page, size: const Size(1200, 700));
    expect(calls.last.method, 'update');
    expect((calls.last.arguments as Map)['requestId'], newRequest);
    await nativeRelease(newRequest);
    expect(session.pointerLocked.value, isFalse);
    expect(calls.last.method, 'update');
  }, variant: _windows);

  testWidgets('locked clicks and wheels have no coordinates and keep their order with keys', (
    tester,
  ) async {
    final session = _GameSession();
    await session.setKeyboardMode(KeyboardMode.translate);
    await pumpSession(tester, SessionPage(session: session));
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: _centre);
    addTearDown(pointer.removePointer);
    await session.lockPointer();
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isFalse);
    session.log.clear();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA, character: 'a');
    await pointer.down(_centre);
    await pointer.moveBy(const Offset(20, 0));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await pointer.up();
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: _centre,
        scrollDelta: Offset(0, -10),
      ),
    );
    expect(session.log, [
      'key $_a down',
      'button left down',
      'key $_a up',
      'button left up',
      startsWith('wheel 0.0,-'),
    ]);
  }, variant: _windows);

  testWidgets('a locked picture stops drawing the remote cursor', (tester) async {
    final shape = (await tester.runAsync(() => createTestImage(width: 12, height: 20)))!;
    addTearDown(shape.dispose);
    final session = _GameSession()
      ..emitCursor(RemoteCursor(shape: shape, position: const Offset(300, 200), displayId: 1));
    await pumpSession(tester, SessionPage(session: session));
    final cursor = find.byWidgetPredicate(
      (widget) => widget is CustomPaint && '${widget.painter.runtimeType}' == '_CursorPainter',
    );
    expect(cursor, findsOneWidget);
    await session.lockPointer();
    await tester.pump();
    expect(cursor, findsNothing);
    await session.unlockPointer();
    await tester.pump();
    expect(cursor, findsOneWidget);
  }, variant: _windows);

  testWidgets('game movement and wheels send every event before a frame', (tester) async {
    final session = _GameSession();
    final layout = VideoLayout.compute(
      remote: const Size(1000, 600),
      viewport: const Size(1000, 600),
      mode: VideoScaleMode.stretch,
    );
    final pointer = RemotePointer(
      session: session,
      layout: () => layout,
      scrollOffset: () => Offset.zero,
      acceptsPosition: (_) => true,
    );
    addTearDown(pointer.dispose);
    void sendBurst() {
      for (var x = 0; x < 1000; x++) {
        pointer.handle(PointerHoverEvent(position: Offset(x.toDouble(), 100)));
      }
      const wheel = PointerScrollEvent(position: Offset(999, 100), scrollDelta: Offset(1, 3));
      pointer.handle(wheel);
      pointer.handle(wheel);
    }

    sendBurst();
    expect(session.log, [
      for (var x = 0; x < 1000; x++) 'move $x.0,100.0',
      'move 999.0,100.0',
      'wheel 1.0,3.0',
      'move 999.0,100.0',
      'wheel 1.0,3.0',
    ]);
    await tester.pump();
    expect(session.log, hasLength(1004));

    session._game(enabled: false);
    session.log.clear();
    pointer.forgetPosition();
    sendBurst();
    expect(session.log, isEmpty);
    await tester.pump();
    expect(session.log, ['move 999.0,100.0', 'wheel 2.0,6.0']);
  });
}
