import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/files/path_ops.dart';
import 'package:kubedesk_desktop/features/session/session_assist_dialogs.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '_harness.dart';

/// A mock session that remembers every power call.
class SpySession extends MockRemoteSession {
  SpySession({super.peerPlatform = DevicePlatform.windows})
    : super(
        options: const MockOptions.test(),
        sessionId: 'assist-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  final List<(RemotePowerAction, bool)> powerCalls = [];

  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) {
    powerCalls.add((action, reconnect));
    return super.power(action, reconnect: reconnect);
  }
}

Future<SpySession> pumpMock(
  WidgetTester tester, {
  DevicePlatform peer = DevicePlatform.windows,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final session = SpySession(peerPlatform: peer);
  addTearDown(session.close);
  await pumpSession(
    tester,
    SessionPage(session: session),
    controls: FakeWindowControls(),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  // The toolbar stays on screen however long a test runs; it would hide itself
  // a few seconds after the page opened.
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  return session;
}

/// Delivers stream events and builds what they changed.
Future<void> flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Lets a menu or dialog open without waiting for endless animations.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 350));
}

Finder _toolbarIcon(IconData icon) => find.descendant(
  of: find.byType(SessionToolbar),
  matching: find.byIcon(icon),
);

KdIconButton _button(WidgetTester tester, IconData icon) => tester.widget<KdIconButton>(
  find.descendant(
    of: find.byType(SessionToolbar),
    matching: find.byWidgetPredicate((w) => w is KdIconButton && w.icon == icon),
  ),
);

/// The entry of the open "more" menu with [label].
MenuItemButton _entry(WidgetTester tester, String label) => tester.widget<MenuItemButton>(
  find.ancestor(of: find.text(label), matching: find.byType(MenuItemButton)).first,
);

/// Camera access is granted per stream, never as a session permission.
final _sessionPermissions = SessionPermission.values.toSet()..remove(SessionPermission.camera);

Set<SessionPermission> _without(Set<SessionPermission> removed) =>
    _sessionPermissions.difference(removed);

void main() {
  group('sessions without the assistance interface', () {
    testWidgets('show none of the new controls and keep everything enabled', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      for (final icon in [Icons.volume_off_rounded, Icons.hide_image_outlined]) {
        expect(find.byIcon(icon), findsNothing, reason: '$icon');
      }
      // The more menu has no recording or remote power either.
      await openToolbarMore(tester);
      expect(find.text('Record session'), findsNothing);
      expect(find.text('Remote power'), findsNothing);
      expect(find.text('Send Ctrl+Alt+Del'), findsOneWidget);
      expect(_button(tester, Icons.content_paste_rounded).onPressed, isNotNull);
      expect(_button(tester, Icons.folder_open_rounded).onPressed, isNotNull);
    });
  });

  group('audio', () {
    testWidgets('the popover switches the sound on and sets the volume', (tester) async {
      final s = await pumpMock(tester);
      expect(s.assistanceState.audioEnabled, isFalse);
      await tester.tap(find.byIcon(Icons.volume_off_rounded));
      await settle(tester);
      expect(find.text('Remote audio'), findsOneWidget);
      // The slider is inert while the sound is off.
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(s.assistanceState.audioEnabled, isTrue);
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await tester.tapAt(tester.getCenter(find.byType(Slider)));
      await settle(tester);
      expect(s.assistanceState.audioEnabled, isTrue);
      expect(s.assistanceState.volume, closeTo(0.5, 0.15));
      expect(find.text('${(s.assistanceState.volume * 100).round()}%'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(s.assistanceState.audioEnabled, isFalse);
    });
  });

  group('privacy mode', () {
    testWidgets('turns on with the input lock option and shows a badge', (tester) async {
      final s = await pumpMock(tester);
      await tester.tap(find.byIcon(Icons.hide_image_outlined));
      await settle(tester);
      expect(find.text("Also lock the other computer's keyboard and mouse"), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      await tester.tap(find.byType(Checkbox));
      await settle(tester);
      // Privacy mode is off: the choice only waits for the next switch-on.
      expect(SessionViewState.of(s).pendingBlockLocalInput, isTrue);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(s.assistanceState.privacyEnabled, isFalse);
      expect(s.assistanceState.privacyBlocksInput, isFalse);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(s.assistanceState.privacyEnabled, isTrue);
      expect(s.assistanceState.privacyBlocksInput, isTrue);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(find.text('Privacy mode on'), findsOneWidget);
      expect(find.byIcon(Icons.hide_image_rounded), findsWidgets);

      // Dropping the option while it runs applies at once.
      await tester.tap(find.byType(Checkbox));
      await settle(tester);
      expect(s.assistanceState.privacyBlocksInput, isFalse);
      expect(s.assistanceState.privacyEnabled, isTrue);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      // The running option is the core's; the waiting choice is left alone.
      expect(SessionViewState.of(s).pendingBlockLocalInput, isTrue);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(s.assistanceState.privacyEnabled, isFalse);
      expect(find.text('Privacy mode on'), findsNothing);
    });

    testWidgets('the checkbox shows what the core reports, not a local copy', (tester) async {
      final s = await pumpMock(tester);
      // Privacy mode was switched on elsewhere, with the lock.
      await tester.runAsync(() => s.setPrivacy(enabled: true, blockLocalInput: true));
      await flush(tester);
      await tester.tap(_toolbarIcon(Icons.hide_image_rounded));
      await settle(tester);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(SessionViewState.of(s).pendingBlockLocalInput, isFalse);

      // The core drops the lock by itself: the checkbox follows.
      await tester.runAsync(() => s.setPrivacy(enabled: true, blockLocalInput: false));
      await flush(tester);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);

      // Turning the lock on while privacy mode runs sends the request again.
      await tester.tap(find.byType(Checkbox));
      await settle(tester);
      expect(s.assistanceState.privacyEnabled, isTrue);
      expect(s.assistanceState.privacyBlocksInput, isTrue);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    });

    testWidgets('a peer that cannot do it gets a toast and the switch stays off', (tester) async {
      final s = await pumpMock(tester, peer: DevicePlatform.linux);
      await tester.tap(find.byIcon(Icons.hide_image_outlined));
      await settle(tester);
      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(s.assistanceState.privacyEnabled, isFalse);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(find.text('The other computer does not support privacy mode.'), findsOneWidget);
      expect(find.text('Privacy mode on'), findsNothing);
    });
  });

  group('recording', () {
    test('file names are safe and carry the container extension', () {
      final at = DateTime(2026, 11, 16, 9, 5, 7);
      expect(
        recordingFilePath(const PathOps('/'), '/home/me/Downloads/KubeDesk', 'Office PC', at),
        '/home/me/Downloads/KubeDesk/Office-PC-20261116-090507.$kRecordingExtension',
      );
      expect(
        recordingFilePath(const PathOps(r'\'), r'C:\Users\me', 'a/b: "c"', at),
        r'C:\Users\me\a-b-c-20261116-090507.webm',
      );
      expect(
        recordingFilePath(const PathOps('/'), '/tmp/', '  ', at),
        '/tmp/session-20261116-090507.webm',
      );
    });

    testWidgets('starts in the default folder and stops again', (tester) async {
      final s = await pumpMock(tester);
      final home = await tester.runAsync(s.files.localHome);
      await chooseFromToolbarMore(tester, 'Record session');
      expect(find.text('Record this session'), findsOneWidget);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).controller!.text, '$home/Downloads/KubeDesk');

      await tester.tap(find.widgetWithText(FilledButton, 'Start recording'));
      await settle(tester);
      final path = s.assistanceState.recordingPath!;
      expect(path, startsWith('$home/Downloads/KubeDesk/Office-PC-'));
      expect(path, endsWith('.webm'));
      expect(find.text('Record this session'), findsNothing);
      expect(find.text('Recording'), findsOneWidget);
      expect(SessionViewState.of(s).recordingFolder, '$home/Downloads/KubeDesk');
      expect(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byWidgetPredicate((w) => w is KdStatusDot && w.tone == KdTone.danger),
        ),
        findsOneWidget,
      );

      await chooseFromToolbarMore(tester, 'Recording');
      expect(find.text(path), findsOneWidget);
      expect(find.byTooltip('Copy path'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Stop recording'));
      await settle(tester);
      expect(s.assistanceState.recordingPath, isNull);
      expect(find.text('Recording'), findsNothing);
    });

    testWidgets('the folder can be typed and the start button needs one', (tester) async {
      final s = await pumpMock(tester);
      await chooseFromToolbarMore(tester, 'Record session');
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Start recording')).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), '/tmp/clips');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Start recording'));
      await settle(tester);
      expect(s.assistanceState.recordingPath, startsWith('/tmp/clips/Office-PC-'));
    });

    testWidgets('a start the core refuses is explained in the dialog', (tester) async {
      final s = await pumpMock(tester);
      await chooseFromToolbarMore(tester, 'Record session');
      // The other side withdraws viewing while the dialog is open.
      s.simulatePermissions(_without({SessionPermission.view}));
      await flush(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Start recording'));
      await settle(tester);
      expect(find.text('The other side did not allow this.'), findsOneWidget);
      expect(s.assistanceState.recordingPath, isNull);
      expect(find.text('Record this session'), findsOneWidget);
    });

    testWidgets('a required recording cannot be stopped and says why', (tester) async {
      final s = await pumpMock(tester);
      s.simulateRecordingPolicy();
      await flush(tester);
      await chooseFromToolbarMore(tester, 'Recording');
      expect(
        find.text(
          "The other computer's policy requires this session to be recorded, so it cannot be stopped.",
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Stop recording')).onPressed,
        isNull,
      );
      expect(s.assistanceState.recordingPath, isNotNull);
    });

    testWidgets('the folder picker browses this computer and returns the choice', (tester) async {
      final s = await pumpMock(tester);
      final home = (await tester.runAsync(s.files.localHome))!;
      await chooseFromToolbarMore(tester, 'Record session');
      await tester.tap(find.widgetWithText(OutlinedButton, 'Choose…'));
      await settle(tester);
      expect(find.text('Choose a folder'), findsOneWidget);
      // The default folder does not exist, so the picker opened its parent.
      expect(find.text('$home/Downloads'), findsOneWidget);

      await tester.tap(find.byTooltip('Up one level'));
      await settle(tester);
      expect(find.text(home), findsOneWidget);
      expect(find.text('Documents'), findsOneWidget);
      await tester.tap(find.text('Documents'));
      await settle(tester);
      expect(find.text('$home/Documents'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Use this folder'));
      await settle(tester);
      expect(find.text('Choose a folder'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '$home/Documents');
    });
  });

  group('power', () {
    /// Opens the more menu, its remote power submenu, and chooses [item].
    Future<void> openPowerMenu(WidgetTester tester, String item) async {
      await chooseFromToolbarMore(tester, 'Remote power');
      await tester.tap(find.text(item));
      await settle(tester);
    }

    testWidgets('lock and sign out ask first and have no reconnect option', (tester) async {
      final s = await pumpMock(tester);
      await openPowerMenu(tester, 'Lock screen');
      expect(find.text('Lock the other computer?'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(s.powerCalls, isEmpty);

      await openPowerMenu(tester, 'Lock screen');
      await tester.tap(find.widgetWithText(FilledButton, 'Lock'));
      await settle(tester);
      expect(s.powerCalls, [(RemotePowerAction.lock, false)]);

      await openPowerMenu(tester, 'Sign out');
      expect(find.text('Sign out of the other computer?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await settle(tester);
      expect(s.powerCalls.last, (RemotePowerAction.logout, false));
      expect(SessionViewState.of(s).restartRequested, isFalse);
    });

    testWidgets('restart reconnects by default and waits behind an overlay', (tester) async {
      final s = await pumpMock(tester);
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await openPowerMenu(tester, 'Restart');
      expect(find.text('Restart the other computer?'), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await settle(tester);
      expect(s.powerCalls, [(RemotePowerAction.restart, true)]);
      expect(s.assistanceState.waitingRestart, isTrue);
      expect(find.text('Waiting for the other computer to restart…'), findsOneWidget);
      expect(
        find.text(
          'The session resumes automatically once it is back. It gives up after 5 minutes.',
        ),
        findsOneWidget,
      );
      expect(SessionViewState.of(s).restartRequested, isTrue);

      gate.complete();
      await settle(tester);
      await tester.pump();
      expect(s.assistanceState.waitingRestart, isFalse);
      expect(find.text('Waiting for the other computer to restart…'), findsNothing);
      expect(SessionViewState.of(s).restartRequested, isFalse);
    });

    testWidgets('restart without the reconnect option sends no wait', (tester) async {
      final s = await pumpMock(tester);
      await openPowerMenu(tester, 'Restart');
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await settle(tester);
      expect(s.powerCalls, [(RemotePowerAction.restart, false)]);
      expect(s.assistanceState.waitingRestart, isFalse);
      expect(SessionViewState.of(s).restartRequested, isFalse);
    });

    testWidgets('a refused call is explained in a toast', (tester) async {
      final s = await pumpMock(tester);
      // Withdrawn between opening the menu and confirming.
      await chooseFromToolbarMore(tester, 'Remote power');
      await tester.tap(find.text('Lock screen'));
      await settle(tester);
      s.simulatePermissions(_without({SessionPermission.restart}));
      await tester.tap(find.widgetWithText(FilledButton, 'Lock'));
      await settle(tester);
      expect(find.text('The other side did not allow this.'), findsOneWidget);
    });
  });

  group('restart overlay', () {
    testWidgets('blocks the picture, cancel ends the session', (tester) async {
      final s = await pumpMock(tester);
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(500, 300));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(520, 310));
      await tester.pump();
      expect(s.debugInputLog.where((e) => e.startsWith('move')), isNotEmpty);

      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await settle(tester);
      expect(find.text('Waiting for the other computer to restart…'), findsOneWidget);
      final before = s.debugInputLog.length;
      await mouse.moveTo(const Offset(560, 330));
      await mouse.down(const Offset(560, 330));
      await mouse.up();
      await tester.pump();
      expect(s.debugInputLog.length, before);

      await tester.tap(find.text('Cancel and disconnect'));
      await settle(tester);
      expect(s.isClosed, isTrue);
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.text('You disconnected.'), findsOneWidget);
      expect(find.text('Waiting for the other computer to restart…'), findsNothing);
      gate.complete();
    });

    testWidgets('a timeout after a restart says the computer did not come back', (tester) async {
      final s = await pumpMock(tester);
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      SessionViewState.of(s).restartRequested = true;
      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await settle(tester);
      s.simulateRestartTimeout();
      await settle(tester);
      expect(find.text('The other computer did not come back after restarting.'), findsOneWidget);
      gate.complete();
    });

    testWidgets('a plain timeout keeps the usual message', (tester) async {
      final s = await pumpMock(tester);
      s.simulateRestartTimeout();
      await settle(tester);
      expect(find.text('The other side did not respond in time.'), findsOneWidget);
      expect(find.text('The other computer did not come back after restarting.'), findsNothing);
    });

    testWidgets('speaks Chinese', (tester) async {
      final s = await pumpMock(tester, locale: const Locale('zh'));
      s.mockRestartGate = Completer<void>().future;
      unawaited(s.power(RemotePowerAction.restart, reconnect: true));
      await settle(tester);
      expect(find.text('等待对方重启…'), findsOneWidget);
      expect(find.text('取消并断开'), findsOneWidget);
    });
  });

  group('what the other side allows', () {
    testWidgets('withdrawn grants grey the buttons and explain why', (tester) async {
      ignorePanelOverflow();
      final s = await pumpMock(tester);
      s.simulatePermissions(
        _without({
          SessionPermission.audio,
          SessionPermission.privacy,
          SessionPermission.restart,
          SessionPermission.clipboardRead,
          SessionPermission.clipboardWrite,
          SessionPermission.fileRead,
          SessionPermission.fileWrite,
          SessionPermission.chat,
        }),
      );
      await flush(tester);
      for (final icon in [
        Icons.volume_off_rounded,
        Icons.hide_image_outlined,
        Icons.content_paste_rounded,
        Icons.folder_open_rounded,
        Icons.chat_bubble_outline_rounded,
      ]) {
        final button = _button(tester, icon);
        expect(button.onPressed, isNull, reason: '$icon');
        expect(button.tooltip, contains('Not allowed by the other side'), reason: '$icon');
      }
      expect(_button(tester, Icons.visibility_outlined).onPressed, isNotNull);

      // In the more menu: remote power is off, with the reason; the rest is on.
      await openToolbarMore(tester);
      expect(_entry(tester, 'Remote power').onPressed, isNull);
      expect(find.byTooltip('Not allowed by the other side'), findsOneWidget);
      for (final label in ['Keyboard mode', 'Record session', 'Send Ctrl+Alt+Del']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(_entry(tester, 'Record session').onPressed, isNotNull);
      expect(_entry(tester, 'Send Ctrl+Alt+Del').onPressed, isNotNull);
      expect(find.text('The other side allows viewing only'), findsNothing);
    });

    testWidgets('one clipboard direction is enough', (tester) async {
      final s = await pumpMock(tester);
      s.simulatePermissions(_without({SessionPermission.clipboardWrite}));
      await flush(tester);
      expect(_button(tester, Icons.content_paste_rounded).onPressed, isNotNull);
    });

    testWidgets('without input the picture is view only and says so', (tester) async {
      final s = await pumpMock(tester);
      s.simulatePermissions(_without({SessionPermission.input}));
      await flush(tester);
      expect(_button(tester, Icons.visibility_outlined).onPressed, isNull);
      await openToolbarMore(tester);
      expect(_entry(tester, 'Keyboard mode').onPressed, isNull);
      expect(_entry(tester, 'Send Ctrl+Alt+Del').onPressed, isNull);
      expect(find.text('The other side allows viewing only'), findsOneWidget);
    });

    testWidgets('recording needs the view grant, except to stop a running one', (tester) async {
      final s = await pumpMock(tester);
      s.simulatePermissions(_without({SessionPermission.view}));
      await flush(tester);
      await openToolbarMore(tester);
      expect(_entry(tester, 'Record session').onPressed, isNull);
      await tester.tapAt(const Offset(5, 400));
      await settle(tester);
      s.simulatePermissions(_sessionPermissions);
      await s.startRecording('a.webm');
      s.simulatePermissions(_without({SessionPermission.view}));
      await flush(tester);
      await openToolbarMore(tester);
      expect(_entry(tester, 'Recording').onPressed, isNotNull);
    });

    testWidgets('an open files panel can still be closed after the grant is withdrawn', (
      tester,
    ) async {
      ignorePanelOverflow();
      final s = await pumpMock(tester);
      await tester.tap(find.byIcon(Icons.folder_open_rounded).first);
      await settle(tester);
      expect(SessionViewState.of(s).filesOpen, isTrue);
      s.simulatePermissions(_without({SessionPermission.fileRead, SessionPermission.fileWrite}));
      await flush(tester);
      expect(_button(tester, Icons.folder_open_rounded).onPressed, isNotNull);
      await tester.tap(_toolbarIcon(Icons.folder_open_rounded));
      await settle(tester);
      expect(SessionViewState.of(s).filesOpen, isFalse);
      expect(_button(tester, Icons.folder_open_rounded).onPressed, isNull);
    });

    testWidgets('a change by the other side shows one toast naming what changed', (tester) async {
      final s = await pumpMock(tester);
      s.simulatePermissions(
        _without({SessionPermission.clipboardRead, SessionPermission.clipboardWrite}),
      );
      await settle(tester);
      expect(
        find.text('The other side turned off: Read clipboard, Write clipboard'),
        findsOneWidget,
      );
      s.simulatePermissions(_sessionPermissions);
      await settle(tester);
      expect(
        find.text('The other side turned on: Read clipboard, Write clipboard'),
        findsOneWidget,
      );
      // Same set again: nothing new to say.
      s.simulatePermissions(_sessionPermissions);
      await settle(tester);
      expect(find.textContaining('The other side turned'), findsOneWidget);
    });

    testWidgets('turning one off and another on in one change is a single toast', (tester) async {
      final s = await pumpMock(tester);
      s.simulatePermissions(_without({SessionPermission.audio}));
      await settle(tester);
      s.simulatePermissions(_without({SessionPermission.chat}));
      await settle(tester);
      expect(
        find.text('The other side turned off: Chat\nThe other side turned on: Audio'),
        findsOneWidget,
      );
    });

    testWidgets('audio and privacy are switched off when the grant goes away', (tester) async {
      final s = await pumpMock(tester);
      await s.setAudio(enabled: true);
      await s.setPrivacy(enabled: true);
      await flush(tester);
      expect(find.text('Privacy mode on'), findsOneWidget);
      s.simulatePermissions(_without({SessionPermission.audio, SessionPermission.privacy}));
      await settle(tester);
      expect(find.text('Privacy mode on'), findsNothing);
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
    });
  });

  group('view only', () {
    testWidgets('toggles on and off with a badge', (tester) async {
      final s = await pumpMock(tester);
      expect(s.viewOnly, isFalse);
      expect(find.text('View only'), findsNothing);
      await tester.tap(_toolbarIcon(Icons.visibility_outlined));
      await tester.pump();
      await tester.pump();
      expect(s.viewOnly, isTrue);
      expect(find.text('View only'), findsOneWidget);
      await tester.tap(_toolbarIcon(Icons.visibility_rounded));
      await tester.pump();
      await tester.pump();
      expect(s.viewOnly, isFalse);
      expect(find.text('View only'), findsNothing);
    });
  });

  group('layout', () {
    for (final brightness in Brightness.values) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('all badges, menus and dialogs fit a small window '
            '(${brightness.name}, ${locale.languageCode})', (tester) async {
          ignorePanelOverflow();
          final s = await pumpMock(
            tester,
            size: const Size(640, 420),
            brightness: brightness,
            locale: locale,
          );
          await s.setAudio(enabled: true);
          await s.setPrivacy(enabled: true);
          await s.setViewOnly(true);
          s.simulateRecordingPolicy();
          await flush(tester);
          expect(tester.takeException(), isNull);
          for (final icon in [Icons.volume_up_rounded, Icons.hide_image_rounded]) {
            await tester.tap(_toolbarIcon(icon));
            await settle(tester);
            expect(tester.takeException(), isNull, reason: '$icon');
            await tester.tapAt(const Offset(5, 400));
            await settle(tester);
          }
          final zh = locale.languageCode == 'zh';
          await chooseFromToolbarMore(tester, zh ? '录像中' : 'Recording');
          expect(tester.takeException(), isNull);
          await tester.tap(find.widgetWithText(TextButton, zh ? '关闭' : 'Close'));
          await settle(tester);
          await chooseFromToolbarMore(tester, zh ? '远程电源' : 'Remote power');
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(zh ? '重启' : 'Restart'));
          await settle(tester);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byType(Checkbox));
          await settle(tester);
          expect(tester.takeException(), isNull);
          s.mockRestartGate = Completer<void>().future;
          unawaited(s.power(RemotePowerAction.restart, reconnect: true));
          await settle(tester);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
