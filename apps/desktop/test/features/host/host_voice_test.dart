import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/host/host_voice.dart';
import 'package:kubedesk_desktop/features/host/incoming_call_page.dart';
import 'package:kubedesk_desktop/features/voice/voice_live.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/open_microphone_settings.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_harness.dart' show pumpApp;
import '../voice/_voice_fakes.dart';
import '_host_harness.dart';

const _callPermissions = {Permission.view, Permission.input, Permission.voice};

final _answer = find.byKey(const ValueKey('incoming-call-answer'));
final _decline = find.byKey(const ValueKey('incoming-call-decline'));
final _countdown = find.byKey(const ValueKey('incoming-call-countdown'));
final _note = find.byKey(const ValueKey('host-voice-note'));
final _callButton = find.byKey(const ValueKey('host-voice-call'));

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

/// A host session of a controller who may use voice, and the call of it.
Future<(HostEnv, HostSessionInfo)> _session(
  WidgetTester tester, {
  Set<Permission> permissions = _callPermissions,
  String name = 'Alex Chen',
}) async {
  final env = await HostEnv.create(tester);
  final session = env.client.simulateHostSession(controllerName: name, permissions: permissions);
  // The notices of calls keep timers; they end with the test.
  addTearDown(() => HostVoice.of(env.client)?.dispose());
  return (env, session);
}

VoiceSession _voiceOf(HostEnv env, HostSessionInfo session) =>
    env.client.sessionVoice(session.sessionId, hosted: true);

HostCoordinator _coordinator(HostEnv env, {bool panel = false}) {
  final coordinator = HostCoordinator(
    client: env.client,
    workspace: env.workspace,
    sessionPanel: panel,
  )..start();
  addTearDown(coordinator.dispose);
  return coordinator;
}

HostPanelController _panel(HostEnv env) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

/// Delivers stream events, then draws what they changed in a window that is as
/// high as the panel wants it to be, as the real window follows the panel.
Future<void> _flushPanel(WidgetTester tester, HostPanelController c, {double extra = 200}) async {
  await _flush(tester);
  tester.view.physicalSize = Size(420, c.size.height + extra);
  await tester.pump();
}

/// Draws the panel afresh in a window of exactly the height the controller asks
/// for, so that anything that does not fit is reported.
Future<void> _pumpExact(WidgetTester tester, HostPanelController c) async {
  await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
  await tester.pump();
}

/// The call window the coordinator opened, drawn.
Future<AuxWindowState> _ring(
  WidgetTester tester,
  HostEnv env,
  HostSessionInfo session, {
  Size size = const Size(420, 380),
}) async {
  env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
  await _flush(tester);
  final aux = env.workspace.auxWindows.values.last;
  await pumpApp(tester, Builder(builder: aux.builder), size: size);
  return aux;
}

void main() {
  group('the window that rings', () {
    testWidgets('opens on top for a call from the controller, and says who calls', (tester) async {
      final (env, session) = await _session(tester);
      final coordinator = _coordinator(env);
      await pumpApp(tester, const SizedBox());
      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      await _flush(tester);

      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Incoming voice call');
      expect(coordinator.openWindows, [aux.viewId]);
      expect(env.host.calls, contains('focus:${aux.viewId}'));

      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(420, 380));
      expect(find.text('Alex Chen is calling you'), findsOneWidget);
      expect(find.text(session.controllerId), findsOneWidget);
      expect(find.textContaining('your microphone is on for the call'), findsOneWidget);
      expect(find.text('Stops ringing in 30 s'), findsOneWidget);
      expect(find.text('Answer'), findsOneWidget);
      expect(find.text('Decline'), findsOneWidget);
    });

    testWidgets('Answer answers the call and the window goes', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      final aux = await _ring(tester, env, session);
      await tester.tap(_answer);
      await _flush(tester);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.active);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.calls, contains('close:${aux.viewId}'));
    });

    testWidgets('Decline declines it, and Decline has the focus', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      expect(tester.widget<OutlinedButton>(_decline).autofocus, isTrue);
      await tester.tap(_decline);
      await _flush(tester);
      final state = _voiceOf(env, session).state!;
      expect(state.phase, VoicePhase.idle);
      expect(state.endReason, VoiceEndReason.rejected);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('Escape declines', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(_voiceOf(env, session).state!.endReason, VoiceEndReason.rejected);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('closing the window with its own button declines too', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      await _flush(tester);
      env.host.emit(WindowClosed(env.workspace.auxWindows.keys.single));
      await _flush(tester);
      expect(_voiceOf(env, session).state!.endReason, VoiceEndReason.rejected);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('a caller who hangs up first takes the window away, with no answer', (
      tester,
    ) async {
      final (env, session) = await _session(tester);
      final coordinator = _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      env.client.simulateVoicePeerHangUp(session.sessionId, hosted: true);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      // Nothing of ours was sent: the call ended for the reason the caller gave.
      expect(_voiceOf(env, session).state!.endReason, VoiceEndReason.peerHungUp);
      // The panel is not on screen; the line about it ends by itself.
      await tester.pump(const Duration(seconds: 9));
    });

    testWidgets('a session that ends takes the window away', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      env.client.simulateHostSessionEnd(session.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('when the time is up the window goes by itself and refuses nothing', (
      tester,
    ) async {
      final clock = ManualClock.install(DateTime(2026, 11, 20, 10));
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      await clock.advance(tester, const Duration(seconds: 20));
      expect(find.text('Stops ringing in 10 s'), findsOneWidget);
      // The last ten seconds are marked.
      expect(
        tester.widget<Text>(_countdown).style!.fontWeight,
        FontWeight.w600,
      );
      expect(env.workspace.auxWindows, hasLength(1));

      await clock.advance(tester, const Duration(seconds: 11));
      expect(env.workspace.auxWindows, isEmpty);
      // The core decides how an unanswered call ends; the window did not decline.
      expect(_voiceOf(env, session).state!.phase, VoicePhase.incoming);
    });

    testWidgets('a call on a session of ours as the controller has no window here', (tester) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      // A call that is not for the computer being controlled: another id, not hosted.
      final viewer = await env.client.connect(const ConnectRequest(peerId: 'office-pc'));
      env.client.simulateIncomingVoiceCall(viewer.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('each controller who calls gets a window', (tester) async {
      final (env, first) = await _session(tester);
      final second = env.client.simulateHostSession(
        controllerName: 'Sam Lee',
        permissions: _callPermissions,
      );
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      env.client.simulateIncomingVoiceCall(first.sessionId, hosted: true);
      env.client.simulateIncomingVoiceCall(second.sessionId, hosted: true);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(2));
    });

    testWidgets('a call that rang before the coordinator started has no window, none is stuck', (
      tester,
    ) async {
      final (env, session) = await _session(tester);
      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      _coordinator(env);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });
  });

  group('the microphone in the window that rings', () {
    var opened = 0;
    setUp(() {
      opened = 0;
      final old = microphoneSettingsOpener;
      microphoneSettingsOpener = () async {
        opened++;
        return true;
      };
      addTearDown(() => microphoneSettingsOpener = old);
    });

    testWidgets('a refused microphone says so in the window, and the call keeps ringing', (
      tester,
    ) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      env.client.simulateMicrophonePermission(MicrophonePermission.denied);
      await tester.tap(_answer);
      await _flush(tester);

      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(find.text('Alex Chen is calling you'), findsNothing);
      expect(env.workspace.auxWindows, hasLength(1));
      expect(_voiceOf(env, session).state!.phase, VoicePhase.incoming);

      await tester.tap(find.byKey(const ValueKey('voice-mic-open-settings')));
      await _flush(tester);
      expect(opened, 1);

      // Closing the question brings the buttons back: it can still be declined.
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _flush(tester);
      expect(find.text('Alex Chen is calling you'), findsOneWidget);
      expect(_answer, findsOneWidget);
    });

    testWidgets('the first time it says why, then answers once the system allows it', (
      tester,
    ) async {
      final (env, session) = await _session(tester);
      _coordinator(env);
      await pumpApp(tester, const SizedBox());
      await _ring(tester, env, session);
      env.client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await tester.tap(_answer);
      await _flush(tester);
      expect(find.text('Use your microphone for calls?'), findsOneWidget);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.incoming);

      // The system says yes this time.
      env.client.simulateMicrophonePermission(MicrophonePermission.granted);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _flush(tester);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.active);
      expect(env.workspace.auxWindows, isEmpty);
    });
  });

  group('the page that rings', () {
    Future<VoiceLive> pumpPage(
      WidgetTester tester, {
      Size size = const Size(420, 380),
      Locale? zh,
    }) async {
      await HostEnv.create(tester);
      final fake = FakeVoiceSession()..ring();
      final live = VoiceLive(fake);
      addTearDown(live.dispose);
      await pumpApp(
        tester,
        IncomingCallPage(
          live: live,
          callerName: 'Alex Chen',
          callerId: '123 456 789',
          onClose: () {},
        ),
        size: size,
      );
      return live;
    }

    for (final size in const [Size(420, 380), Size(320, 568)]) {
      testWidgets('fits ${size.width.round()} wide, with the question about the microphone', (
        tester,
      ) async {
        final live = await pumpPage(tester, size: size);
        expect(tester.takeException(), isNull);
        final fake = live.session as FakeVoiceSession;
        fake.permission = MicrophonePermission.notDetermined;
        await tester.tap(_answer);
        await _flush(tester);
        expect(find.text('Use your microphone for calls?'), findsOneWidget);
        expect(tester.takeException(), isNull);
        live.dismissGuide();
        fake.permission = MicrophonePermission.denied;
        await _flush(tester);
        await tester.tap(_answer);
        await _flush(tester);
        expect(find.text('Microphone access is off'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('does not close while the call rings, and closes when it does not', (
      tester,
    ) async {
      var closed = 0;
      await HostEnv.create(tester);
      final fake = FakeVoiceSession()..ring();
      final live = VoiceLive(fake);
      addTearDown(live.dispose);
      await pumpApp(
        tester,
        IncomingCallPage(
          live: live,
          callerName: 'Alex Chen',
          callerId: '',
          onClose: () => closed++,
        ),
        size: const Size(420, 380),
      );
      // No caller ID, no empty line for it.
      expect(find.text(''), findsNothing);
      expect(closed, 0);
      fake.active();
      await _flush(tester);
      expect(closed, 1);
    });
  });

  group('the control panel', () {
    testWidgets(
      'has a button to call a controller who may use voice, and none for one who may not',
      (
        tester,
      ) async {
        final env = await HostEnv.create(tester);
        final c = _panel(env)..start();
        env.client.simulateHostSession(
          permissions: const {Permission.view, Permission.input},
          controllerName: 'Alex Chen',
        );
        // Room for the line that the second controller brings to the bar.
        await pumpApp(
          tester,
          HostPanelPage(controller: c),
          size: Size(420, c.size.height + HostPanelController.collaborationBarExtra),
        );
        expect(_callButton, findsNothing);

        final second = env.client.simulateHostSession(
          permissions: _callPermissions,
          controllerName: 'Sam Lee',
        );
        await _flushPanel(tester, c);
        // The first session has no voice; the bar tells about that one.
        expect(_callButton, findsNothing);
        await env.client.disconnectHostSession(env.client.currentHostSessions.first.sessionId);
        await _flushPanel(tester, c);
        expect(env.client.currentHostSessions.single.sessionId, second.sessionId);
        expect(_callButton, findsOneWidget);
      },
    );

    testWidgets('the slim bar: calling, in a call with mute and Hang up, and the window follows', (
      tester,
    ) async {
      final clock = ManualClock.install(DateTime(2026, 11, 20, 10));
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height + 200));
      final id = c.viewId!;
      expect(c.size.height, HostPanelController.collapsedHeight);
      expect(_note, findsNothing);

      await tester.tap(_callButton);
      await _flushPanel(tester, c);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.outgoing);
      expect(find.text('Calling Alex Chen…'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-hang-up')), findsOneWidget);
      expect(_callButton, findsNothing);
      const calling =
          HostPanelController.collapsedHeight +
          HostPanelController.voiceNoteBase +
          HostPanelController.voiceBarGap;
      expect(c.size.height, calling);
      expect(
        env.host.windows.firstWhere((w) => w.viewId == id).content.size,
        const Size(HostPanelController.width, calling),
      );

      env.client.simulateVoicePeerAnswer(session.sessionId, hosted: true);
      await _flushPanel(tester, c);
      expect(find.text('In a call with Alex Chen'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-elapsed')), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mute')), findsOneWidget);
      await clock.advance(tester, const Duration(seconds: 75));
      expect(find.text('01:15'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-mute')));
      await _flushPanel(tester, c);
      expect(_voiceOf(env, session).state!.localMuted, isTrue);
      expect(find.text('You are muted'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _flushPanel(tester, c);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.idle);
      expect(_note, findsNothing);
      expect(c.size.height, HostPanelController.collapsedHeight);
      expect(_callButton, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the expanded panel carries the call under the details', (tester) async {
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      c.toggleCollapsed();
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height + 200));
      final before = c.size.height;

      await tester.tap(_callButton);
      await _flushPanel(tester, c);
      expect(find.text('Calling Alex Chen…'), findsOneWidget);
      expect(
        c.size.height,
        before + HostPanelController.voiceNoteBase + HostPanelController.voiceNoteGap,
      );

      env.client.simulateVoicePeerAnswer(session.sessionId, hosted: true);
      await _flushPanel(tester, c);
      expect(find.text('In a call with Alex Chen'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _flushPanel(tester, c);
      expect(c.size.height, before);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a call from the controller can be answered here too', (tester) async {
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height + 120));
      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      await _flushPanel(tester, c);
      expect(find.text('Alex Chen is calling you'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _flushPanel(tester, c);
      expect(_voiceOf(env, session).state!.phase, VoicePhase.active);
      expect(find.text('In a call with Alex Chen'), findsOneWidget);
    });

    testWidgets('a call that ended is told in three lines of room, then goes', (tester) async {
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height + 120));
      await tester.tap(_callButton);
      await _flushPanel(tester, c);
      env.client.simulateVoicePeerHangUp(session.sessionId, hosted: true);
      await _flushPanel(tester, c);
      expect(find.text('The other side hung up.'), findsOneWidget);
      expect(
        c.size.height,
        HostPanelController.collapsedHeight +
            HostPanelController.voiceNoteEnd +
            HostPanelController.voiceBarGap,
      );
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 9));
      await _flushPanel(tester, c);
      expect(find.text('The other side hung up.'), findsNothing);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('the microphone question has room, and the way to the settings', (tester) async {
      var opened = 0;
      final old = microphoneSettingsOpener;
      microphoneSettingsOpener = () async {
        opened++;
        return true;
      };
      addTearDown(() => microphoneSettingsOpener = old);

      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height + 200));
      env.client.simulateMicrophonePermission(MicrophonePermission.denied);
      await tester.tap(_callButton);
      await _flushPanel(tester, c);

      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(
        c.size.height,
        HostPanelController.collapsedHeight +
            HostPanelController.voiceNoteGuide +
            HostPanelController.voiceBarGap,
      );
      expect(_voiceOf(env, session).state!.phase, VoicePhase.idle);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('voice-mic-open-settings')));
      await _flushPanel(tester, c);
      expect(opened, 1);
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _flushPanel(tester, c);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('a call brings the window back after it was closed', (tester) async {
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      env.host.emit(WindowClosed(c.viewId!));
      await _flushPanel(tester, c);
      expect(c.dismissed, isTrue);
      expect(c.viewId, isNull);

      env.client.simulateIncomingVoiceCall(session.sessionId, hosted: true);
      await _flushPanel(tester, c);
      expect(c.dismissed, isFalse);
      expect(c.viewId, isNotNull);
    });

    testWidgets('fits the window in every state, in both languages', (tester) async {
      final (env, session) = await _session(tester);
      final c = _panel(env)..start();
      await _flushPanel(tester, c);
      final voice = HostVoice.of(env.client)!.liveOf(session.sessionId);
      final client = env.client;
      final steps = <(String, Future<void> Function())>[
        ('ringing', () async => client.simulateIncomingVoiceCall(session.sessionId, hosted: true)),
        ('declined', () => voice.reject()),
        ('calling', () async => await voice.start()),
        (
          'in a call',
          () async => client.simulateVoicePeerAnswer(session.sessionId, hosted: true),
        ),
        ('muted', () => voice.toggleMute()),
        (
          'the other side hung up',
          () async => client.simulateVoicePeerHangUp(session.sessionId, hosted: true),
        ),
        ('end dismissed', () async => voice.dismissEnd()),
        (
          'microphone refused',
          () async {
            client.simulateMicrophonePermission(MicrophonePermission.denied);
            await voice.start();
          },
        ),
        ('refusal dismissed', () async => voice.dismissGuide()),
        (
          'microphone not asked yet',
          () async {
            client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
            await voice.start();
          },
        ),
        (
          'question dismissed',
          () async {
            voice.dismissGuide();
            client.simulateMicrophonePermission(MicrophonePermission.granted);
          },
        ),
      ];
      for (final darkChinese in [false, true]) {
        if (darkChinese) await env.useChineseAndDark(tester);
        for (final collapsed in [true, false]) {
          if (c.collapsed != collapsed) c.toggleCollapsed();
          for (final (name, step) in steps) {
            // The panel is off screen while the state changes, then drawn afresh
            // in a window of the height the controller asks for.
            await pumpApp(tester, const SizedBox());
            await step();
            await _flush(tester);
            await _pumpExact(tester, c);
            expect(tester.takeException(), isNull, reason: '$name (collapsed: $collapsed)');
          }
        }
      }
    });
  });

  group('the card in the main window', () {
    testWidgets('has the call button and the call itself', (tester) async {
      final (env, session) = await _session(tester);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 700),
      );
      await _flush(tester);
      expect(_callButton, findsOneWidget);
      expect(_note, findsNothing);

      await tester.tap(_callButton);
      await _flush(tester);
      expect(find.text('Calling Alex Chen…'), findsOneWidget);
      env.client.simulateVoicePeerAnswer(session.sessionId, hosted: true);
      await _flush(tester);
      expect(find.text('In a call with Alex Chen'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mute')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('voice-hang-up')));
      await _flush(tester);
      expect(_note, findsNothing);
    });

    testWidgets('has no call button for a controller who may not use voice', (tester) async {
      final (_, _) = await _session(tester, permissions: const {Permission.view});
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(420, 700),
      );
      await _flush(tester);
      expect(_callButton, findsNothing);
    });
  });
}
