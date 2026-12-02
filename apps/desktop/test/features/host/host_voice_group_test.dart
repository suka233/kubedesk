import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/host/host_collaboration.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/host/host_voice.dart';
import 'package:kubedesk_desktop/features/host/host_voice_group.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

const _voicePermissions = {Permission.view, Permission.input, Permission.voice};

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

/// The collaboration of the mock host, which writes down what the interface asks
/// of it and can be told to fail.
class _SpyHostCollaboration implements HostCollaborationAccess {
  _SpyHostCollaboration(this.inner);

  final MockHostCollaboration inner;

  /// What was asked, in order: `mute 0 2`, `local-mute 0 true`, `leave 0`,
  /// `join 0`.
  final List<String> calls = [];
  KdError? failNext;

  /// When set, the next join waits for it.
  Completer<void>? holdJoin;

  Future<void> _record(String call, Future<void> Function() action) async {
    calls.add(call);
    if (call.startsWith('join') && holdJoin != null) {
      final hold = holdJoin!;
      holdJoin = null;
      await hold.future;
    }
    final error = failNext;
    if (error != null) {
      failNext = null;
      throw error;
    }
    await action();
  }

  @override
  List<HostCollaborationDesktop> get desktops => inner.desktops;
  @override
  Stream<List<HostCollaborationDesktop>> get changes => inner.changes;
  @override
  Stream<HostCollaborationNotice> get notices => inner.notices;
  @override
  Future<void> reclaim(String desktopId) => inner.reclaim(desktopId);
  @override
  Future<void> unlock(String desktopId) => inner.unlock(desktopId);
  @override
  Future<void> transfer(String desktopId, int participantId) =>
      inner.transfer(desktopId, participantId);
  @override
  Future<void> muteVoiceParticipant(String desktopId, int participantId) =>
      _record('mute $desktopId $participantId', () {
        return inner.muteVoiceParticipant(desktopId, participantId);
      });
  @override
  Future<void> joinLocalVoice(String desktopId) =>
      _record('join $desktopId', () => inner.joinLocalVoice(desktopId));
  @override
  Future<void> setLocalVoiceMuted(String desktopId, bool muted) =>
      _record('local-mute $desktopId $muted', () => inner.setLocalVoiceMuted(desktopId, muted));
  @override
  Future<void> leaveLocalVoice(String desktopId) =>
      _record('leave $desktopId', () => inner.leaveLocalVoice(desktopId));
}

class _VoiceClient extends HostSpyClient {
  _VoiceClient()
    : super(
        options: const MockOptions.test(
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );

  late final _SpyHostCollaboration spy = _SpyHostCollaboration(mockHostCollaboration);

  MockSessionCollaboration get room => mockHostCollaboration.room;

  @override
  HostCollaborationAccess get hostCollaborationAccess => spy;
}

const _names = ['Mia Chen', 'Ben Okafor', '林悦', 'Ravi Patel', 'Sam Lee', 'Ada Lin', 'Joy Wu'];

/// A computer with [controllers] controllers connected, who may use voice. They
/// join in the order of [_names], so their participant IDs are 1, 2, 3 and on.
Future<(HostEnv, _VoiceClient)> _scene(WidgetTester tester, {int controllers = 2}) async {
  final client = _VoiceClient();
  final env = await HostEnv.create(tester, spy: client);
  for (var i = 0; i < controllers; i++) {
    client.simulateHostSession(
      controllerName: _names[i],
      controllerPlatform: DevicePlatform.windows,
      permissions: _voicePermissions,
    );
  }
  // The notices of calls keep timers; they end with the test.
  addTearDown(() => HostVoice.of(client)?.dispose());
  // The client closes the roster before it ends the calls that are in it.
  addTearDown(() => client.room.simulateVoiceLeave(0));
  await _flush(tester);
  return (env, client);
}

Future<void> _card(WidgetTester tester, {Size size = const Size(560, 1100)}) => pumpApp(
  tester,
  const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
  size: size,
);

HostPanelController _panel(HostEnv env) {
  final c = HostPanelController(
    client: env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  )..start();
  addTearDown(c.dispose);
  return c;
}

/// Draws the panel in a window of exactly the height it asks for, so that what
/// does not fit is reported.
Future<void> _pumpExact(WidgetTester tester, HostPanelController c) async {
  await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
  await tester.pump();
  expect(tester.takeException(), isNull);
}

/// Gives the window room to grow into, so that the frames that deliver what is
/// about to change are not measured against the old height.
void _room(WidgetTester tester, HostPanelController c) {
  tester.view.physicalSize = Size(420, c.size.height + 400);
}

/// Delivers stream events, then draws the panel in exactly the height it asks
/// for now, and says if anything did not fit.
Future<void> _refresh(WidgetTester tester, HostPanelController c) async {
  await _flush(tester);
  tester.view.physicalSize = Size(420, c.size.height);
  await tester.pump();
  expect(tester.takeException(), isNull);
}

final _cardZone = find.byKey(const ValueKey('host-card-voice-0'));
final _panelZone = find.byKey(const ValueKey('host-panel-voice-group'));
final _panelBar = find.byKey(const ValueKey('host-panel-voice-bar'));
final _join = find.byKey(const ValueKey('host-voice-join'));
final _localOut = find.byKey(const ValueKey('host-voice-local-out'));
final _localMute = find.byKey(const ValueKey('host-voice-local-mute'));
final _leave = find.byKey(const ValueKey('host-voice-local-leave'));
final _callButton = find.byKey(const ValueKey('host-voice-call'));
final _note = find.byKey(const ValueKey('host-voice-note'));
final _wave = find.byKey(const ValueKey('voice-wave'));

Finder _row(int id) => find.byKey(ValueKey('host-voice-row-$id'));
Finder _status(int id) => find.byKey(ValueKey('host-voice-status-$id'));
Finder _muteButton(int id) => find.byKey(ValueKey('host-voice-mute-$id'));

String _statusOf(WidgetTester tester, int id) => tester.widget<Text>(_status(id)).data!;

bool _muteEnabled(WidgetTester tester, int id) =>
    tester.widget<KdIconButton>(_muteButton(id)).onPressed != null;

void main() {
  group('the card', () {
    testWidgets('has no voice box until several controllers talk', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      expect(_cardZone, findsNothing);
      // Somebody who talks alone is a call with nobody to talk to: nothing to
      // list while the one who stays has its own one-to-one line.
      client.room.simulateVoiceJoin(1);
      await _flush(tester);
      expect(_cardZone, findsOneWidget);
      client.room.simulateVoiceLeave(1);
      await _flush(tester);
      expect(_cardZone, findsNothing);
    });

    testWidgets('lists who is in the call and says that this computer is not', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      expect(_callButton, findsNWidgets(2));
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);

      expect(find.descendant(of: _cardZone, matching: find.text('Voice')), findsOneWidget);
      expect(find.descendant(of: _cardZone, matching: find.text('2 people')), findsOneWidget);
      expect(_row(1), findsOneWidget);
      expect(_row(2), findsOneWidget);
      expect(_row(0), findsNothing);
      expect(find.text('Mia Chen'), findsWidgets);
      expect(_statusOf(tester, 1), 'In the call');
      expect(_statusOf(tester, 2), 'In the call');
      // This computer is out of it: a sentence and a button, not a line of its own.
      expect(_localOut, findsOneWidget);
      expect(
        find.text('Remote participants are on a call. This computer has not joined'),
        findsOneWidget,
      );
      expect(_join, findsOneWidget);
      expect(_localMute, findsNothing);
      expect(_leave, findsNothing);
      // The call buttons of the one-to-one lines give way to the button to join.
      expect(_callButton, findsNothing);

      // The call ends: the box goes, and the call buttons are back.
      client.room
        ..simulateVoiceLeave(1)
        ..simulateVoiceLeave(2);
      await _flush(tester);
      expect(_cardZone, findsNothing);
      expect(_callButton, findsNWidgets(2));
    });

    testWidgets('marks who talks, with a wave in the title, and who is muted', (tester) async {
      final (_, client) = await _scene(tester, controllers: 3);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(3);
      await _flush(tester);
      expect(find.descendant(of: _cardZone, matching: _wave), findsNothing);
      expect(find.byKey(const ValueKey('speaking-halo')), findsNothing);

      client.room.simulateVoiceLevel(2, 0.05);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_statusOf(tester, 2), 'Talking');
      expect(_statusOf(tester, 1), 'In the call');
      expect(find.descendant(of: _cardZone, matching: _wave), findsOneWidget);
      expect(
        find.descendant(of: _row(2), matching: find.byKey(const ValueKey('speaking-halo'))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row(1), matching: find.byKey(const ValueKey('speaking-halo'))),
        findsNothing,
      );

      client.room.simulateVoiceLevel(2, 0.001);
      await _flush(tester);
      expect(_statusOf(tester, 2), 'In the call');
      expect(find.descendant(of: _cardZone, matching: _wave), findsNothing);

      client.room.simulateVoiceMute(3, true);
      await _flush(tester);
      expect(_statusOf(tester, 3), 'Muted');
      expect(
        find.descendant(of: _row(3), matching: find.byKey(const ValueKey('voice-badge-muted'))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row(1), matching: find.byKey(const ValueKey('voice-badge-muted'))),
        findsNothing,
      );
    });

    testWidgets('mutes one controller, who can then not be muted again', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      expect(find.byTooltip('Mute Ben Okafor'), findsOneWidget);
      expect(_muteEnabled(tester, 2), isTrue);

      await tester.tap(_muteButton(2));
      await _flush(tester);
      expect(client.spy.calls, ['mute 0 2']);
      expect(client.room.state.byId(2)!.voiceMuted, isTrue);
      expect(client.room.state.byId(1)!.voiceMuted, isFalse);
      expect(_statusOf(tester, 2), 'Muted');
      expect(_statusOf(tester, 1), 'In the call');

      // Grey, and it says that the controller turns it on again themselves.
      expect(_muteEnabled(tester, 2), isFalse);
      expect(_muteEnabled(tester, 1), isTrue);
      expect(find.byTooltip('Ben Okafor is muted and can unmute themselves'), findsOneWidget);
      await tester.tap(_muteButton(2), warnIfMissed: false);
      await _flush(tester);
      expect(client.spy.calls, ['mute 0 2']);

      // The controller unmutes: the button is back.
      client.room.simulateVoiceMute(2, false);
      await _flush(tester);
      expect(_muteEnabled(tester, 2), isTrue);
      expect(_statusOf(tester, 2), 'In the call');
    });

    testWidgets('says so when muting did not work', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      client.spy.failNext = const KdError('unavailable');
      await tester.tap(_muteButton(1));
      await _flush(tester);
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(_statusOf(tester, 1), 'In the call');
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('gives this computer a line of its own with a mute switch and Leave', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(0);
      await _flush(tester);

      expect(find.descendant(of: _cardZone, matching: find.text('3 people')), findsOneWidget);
      expect(_row(0), findsOneWidget);
      expect(find.descendant(of: _row(0), matching: find.text('This computer')), findsOneWidget);
      expect(_statusOf(tester, 0), 'In the call');
      expect(_localOut, findsNothing);
      expect(_join, findsNothing);
      // The person here is first, then the controllers in the order they came.
      expect(
        tester.getTopLeft(_row(0)).dy,
        lessThan(tester.getTopLeft(_row(1)).dy),
      );
      expect(find.byTooltip('Mute microphone'), findsOneWidget);
      // No button to mute this computer as if it were a controller.
      expect(_muteButton(0), findsNothing);

      await tester.tap(_localMute);
      await _flush(tester);
      expect(client.spy.calls, ['local-mute 0 true']);
      expect(client.room.state.byId(0)!.voiceMuted, isTrue);
      expect(_statusOf(tester, 0), 'Muted');
      expect(find.byTooltip('Unmute microphone'), findsOneWidget);
      expect(tester.widget<KdIconButton>(_localMute).selected, isTrue);

      await tester.tap(_localMute);
      await _flush(tester);
      expect(client.spy.calls, ['local-mute 0 true', 'local-mute 0 false']);
      expect(client.room.state.byId(0)!.voiceMuted, isFalse);
      expect(_statusOf(tester, 0), 'In the call');

      expect(find.byTooltip('Leave voice'), findsOneWidget);
      await tester.tap(_leave);
      await _flush(tester);
      expect(client.spy.calls.last, 'leave 0');
      expect(client.room.state.byId(0)!.inVoice, isFalse);
      // The call goes on for the others, and this computer is told to be out of it.
      expect(find.descendant(of: _cardZone, matching: find.text('2 people')), findsOneWidget);
      expect(_row(0), findsNothing);
      expect(_localOut, findsOneWidget);
      expect(_join, findsOneWidget);
    });

    testWidgets('takes this computer\'s place in the call from the roster, not from a call', (
      tester,
    ) async {
      // The one who called first has gone, and the call it answered with it: this
      // computer is still in the call, as the roster says.
      final (env, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(0);
      await _flush(tester);
      expect(env.client.sessionVoice('host-1', hosted: true).state!.phase, VoicePhase.idle);
      expect(_row(0), findsOneWidget);
      expect(_localOut, findsNothing);
      expect(_note, findsNothing);
    });

    testWidgets('joins the call that goes on without this computer', (tester) async {
      final (env, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);

      await tester.tap(_join);
      await _flush(tester);
      // It went through the desktop, with this computer's own audio devices.
      expect(client.spy.calls, ['join 0']);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(_row(0), findsOneWidget);
      expect(_localOut, findsNothing);
      expect(find.descendant(of: _cardZone, matching: find.text('3 people')), findsOneWidget);
      // No call was placed to a controller, so no one-to-one line has anything to say.
      for (final id in ['host-1', 'host-2']) {
        expect(env.client.sessionVoice(id, hosted: true).state!.phase, VoicePhase.idle);
      }
      expect(_note, findsNothing);
    });

    testWidgets('is shut while it joins, so that it is not asked twice', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      final hold = Completer<void>();
      client.spy.holdJoin = hold;
      await tester.tap(_join);
      await _flush(tester);
      expect(HostCollaboration.of(client)!.joining('0'), isTrue);
      expect(tester.widget<FilledButton>(_join).onPressed, isNull);
      // A second press while the first is under way does nothing.
      expect(await HostCollaboration.of(client)!.joinLocalVoice('0'), isFalse);
      expect(client.spy.calls, ['join 0']);

      hold.complete();
      await _flush(tester);
      expect(HostCollaboration.of(client)!.joining('0'), isFalse);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(client.spy.calls, ['join 0']);
    });

    testWidgets('asks about the microphone first, and joins once it is allowed', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await _flush(tester);

      await tester.tap(_join);
      await _flush(tester);
      expect(find.text('Use your microphone for calls?'), findsOneWidget);
      expect(client.room.state.byId(0)!.inVoice, isFalse);
      // Nothing went to the core yet, and the line about being out of the call
      // gave its place to the question.
      expect(client.spy.calls, isEmpty);
      expect(_localOut, findsNothing);
      expect(_join, findsNothing);

      client.simulateMicrophonePermission(MicrophonePermission.granted);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _flush(tester);
      expect(client.spy.calls, ['join 0']);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(find.text('Use your microphone for calls?'), findsNothing);
      expect(_row(0), findsOneWidget);
    });

    testWidgets('says that the microphone is refused, with the way to the settings', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.denied);
      await _flush(tester);

      await tester.tap(_join);
      await _flush(tester);
      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mic-open-settings')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-mic-continue')), findsNothing);
      expect(client.spy.calls, isEmpty);

      // Putting it away brings the line and the button back.
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await _flush(tester);
      expect(find.text('Microphone access is off'), findsNothing);
      expect(_localOut, findsOneWidget);
      expect(tester.widget<FilledButton>(_join).onPressed, isNotNull);
    });

    testWidgets('a system that refuses the microphone after Continue leads to the same words', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await _flush(tester);
      await tester.tap(_join);
      await _flush(tester);
      client.simulateMicrophonePermission(MicrophonePermission.denied);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _flush(tester);
      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(client.spy.calls, isEmpty);
    });

    testWidgets('a microphone that the core refuses is the same question, not an error', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      // The system said yes when asked; the process that opens it was refused.
      client.spy.failNext = const KdError('microphone_permission_denied');
      await tester.tap(_join);
      await _flush(tester);
      expect(client.spy.calls, ['join 0']);
      expect(find.text('Microphone access is off'), findsOneWidget);
      expect(find.text('The call did not work. Try again.'), findsNothing);
    });

    testWidgets('tells a failure that comes after Continue, with the question still there', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await _flush(tester);
      await tester.tap(_join);
      await _flush(tester);
      client.simulateMicrophonePermission(MicrophonePermission.granted);
      client.spy.failNext = const KdError(KdErrorCode.noActiveGroupVoice);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _flush(tester);
      expect(find.text('This call has already ended'), findsOneWidget);
      expect(find.text('Use your microphone for calls?'), findsNothing);
      expect(_localOut, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('lets go of the question when the call ends, and does not bring it back', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await _flush(tester);
      await tester.tap(_join);
      await _flush(tester);
      expect(find.text('Use your microphone for calls?'), findsOneWidget);

      client.room
        ..simulateVoiceLeave(1)
        ..simulateVoiceLeave(2);
      await _flush(tester);
      expect(_cardZone, findsNothing);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      expect(_localOut, findsOneWidget);
      expect(find.text('Use your microphone for calls?'), findsNothing);
      expect(tester.widget<FilledButton>(_join).onPressed, isNotNull);
    });

    testWidgets('says so in a toast when the call has ended meanwhile', (tester) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      client.spy.failNext = const KdError(KdErrorCode.noActiveGroupVoice);
      await tester.tap(_join);
      await _flush(tester);
      expect(find.text('This call has already ended'), findsOneWidget);
      // Nothing about being busy or a call that is going on: it is a plain failure.
      expect(find.textContaining('cannot join this call right now'), findsNothing);
      expect(find.text('A call is already in progress.'), findsNothing);
      expect(client.room.state.byId(0)!.inVoice, isFalse);
      expect(_localOut, findsOneWidget);
      // It can be tried again.
      expect(tester.widget<FilledButton>(_join).onPressed, isNotNull);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('tells it when the audio devices are not there, or otherwise failed', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      client.spy.failNext = const KdError('unavailable');
      await tester.tap(_join);
      await _flush(tester);
      expect(
        find.text('The audio devices of this computer are not available right now'),
        findsOneWidget,
      );
      // The first toast goes before the next one can come.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      client.spy.failNext = const KdError('network');
      await tester.tap(_join);
      await _flush(tester);
      expect(find.text('The call did not work. Try again.'), findsOneWidget);
      expect(client.spy.calls, ['join 0', 'join 0']);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('has the button to join whatever the controllers may do about calls', (
      tester,
    ) async {
      final client = _VoiceClient();
      await HostEnv.create(tester, spy: client);
      // Neither controller was given voice: joining is this computer's own business.
      for (final name in ['Mia Chen', 'Ben Okafor']) {
        client.simulateHostSession(controllerName: name);
      }
      addTearDown(() => HostVoice.of(client)?.dispose());
      await _flush(tester);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      expect(_cardZone, findsOneWidget);
      expect(_localOut, findsOneWidget);
      expect(_join, findsOneWidget);
      await tester.tap(_join);
      await _flush(tester);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
    });
  });

  group('the first call', () {
    testWidgets('still rings the window that asks, and the box waits for the answer', (
      tester,
    ) async {
      final (env, client) = await _scene(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await _card(tester);
      // The controller who calls is in the call at once, the other one is not.
      client.room.simulateVoiceJoin(1);
      client.simulateIncomingVoiceCall('host-1', hosted: true);
      await _flush(tester);

      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Incoming voice call');
      expect(_cardZone, findsNothing);
      expect(find.text('Mia Chen is calling you'), findsOneWidget);

      // The window answers it, as it always did.
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(420, 380));
      expect(find.text('Mia Chen is calling you'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('incoming-call-answer')));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      // Answered: this computer is in the call, among the people of it.
      await _card(tester);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(_cardZone, findsOneWidget);
      expect(_row(0), findsOneWidget);
      expect(_row(1), findsOneWidget);
      expect(_localOut, findsNothing);
      expect(_note, findsNothing);
    });

    testWidgets('declined, this computer is told to be out of the call, and can join', (
      tester,
    ) async {
      final (_, client) = await _scene(tester);
      await _card(tester);
      client.room.simulateVoiceJoin(1);
      client.simulateIncomingVoiceCall('host-1', hosted: true);
      await _flush(tester);
      expect(_cardZone, findsNothing);

      await tester.tap(find.byKey(const ValueKey('voice-decline')));
      await _flush(tester);
      expect(client.room.state.byId(0)!.inVoice, isFalse);
      expect(_cardZone, findsOneWidget);
      expect(_localOut, findsOneWidget);
      expect(_join, findsOneWidget);

      await tester.tap(_join);
      await _flush(tester);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(_row(0), findsOneWidget);
    });
  });

  group('one controller', () {
    testWidgets('keeps the one-to-one lines of a call', (tester) async {
      final (_, client) = await _scene(tester, controllers: 1);
      await _card(tester);
      expect(_callButton, findsOneWidget);
      client.simulateIncomingVoiceCall('host-1', hosted: true);
      await _flush(tester);
      expect(find.text('Mia Chen is calling you'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _flush(tester);
      expect(_note, findsOneWidget);
      expect(find.text('In a call with Mia Chen'), findsOneWidget);
      expect(_cardZone, findsNothing);
    });

    testWidgets('keeps them even when the call is on in the roster', (tester) async {
      final (_, client) = await _scene(tester, controllers: 1);
      await _card(tester);
      client.room.simulateVoiceJoin(1);
      client.simulateIncomingVoiceCall('host-1', hosted: true);
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('voice-answer')));
      await _flush(tester);
      // The roster says the call is on and this computer is in it, and its own call
      // has a note: that note is the line.
      expect(client.room.state.voiceActive, isTrue);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(_note, findsOneWidget);
      expect(_cardZone, findsNothing);
    });

    testWidgets('gets the box when the call is on and its own call has nothing to tell', (
      tester,
    ) async {
      final (_, client) = await _scene(tester, controllers: 1);
      await _card(tester);
      client.room.simulateVoiceJoin(1);
      await _flush(tester);
      expect(_cardZone, findsOneWidget);
      expect(find.descendant(of: _cardZone, matching: find.text('1 person')), findsOneWidget);
      expect(_localOut, findsOneWidget);
      expect(_callButton, findsNothing);
    });

    testWidgets('has no voice at all while nobody is in a call', (tester) async {
      await _scene(tester, controllers: 1);
      await _card(tester);
      expect(_cardZone, findsNothing);
      expect(_callButton, findsOneWidget);
      expect(_note, findsNothing);
    });
  });

  group('the small window', () {
    testWidgets('is one line on the slim bar and grows by it, and shrinks back', (tester) async {
      final (env, client) = await _scene(tester, controllers: 3);
      final c = _panel(env);
      await _flush(tester);
      final before = c.size.height;
      await _pumpExact(tester, c);
      expect(_panelBar, findsNothing);

      _room(tester, c);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _refresh(tester, c);
      expect(c.size.height, before + HostPanelController.voiceGroupBarExtra);
      // The window itself followed.
      final window = env.host.windows.firstWhere((w) => w.viewId == c.viewId);
      expect(window.content.size.height, c.size.height);

      // One line: the title and how many, and no list of people.
      expect(_panelBar, findsOneWidget);
      expect(find.descendant(of: _panelBar, matching: find.text('Voice')), findsOneWidget);
      expect(find.descendant(of: _panelBar, matching: find.text('2 people')), findsOneWidget);
      expect(_row(1), findsNothing);
      expect(tester.getSize(_panelBar).height, HostVoiceGroupBar.height);
      expect(_join, findsOneWidget);
      expect(find.byTooltip(RegExp('Join voice')), findsOneWidget);
      expect(_callButton, findsNothing);

      // Somebody talks: a wave, and the window does not change.
      client.room.simulateVoiceLevel(1, 0.05);
      await _refresh(tester, c);
      expect(find.descendant(of: _panelBar, matching: _wave), findsOneWidget);
      expect(c.size.height, before + HostPanelController.voiceGroupBarExtra);

      client.room
        ..simulateVoiceLeave(1)
        ..simulateVoiceLeave(2);
      await _refresh(tester, c);
      expect(c.size.height, before);
      expect(_panelBar, findsNothing);
      expect(find.byKey(const ValueKey('host-voice-call')), findsNWidgets(1));
    });

    testWidgets('has the switches of this computer on the slim bar once it is in the call', (
      tester,
    ) async {
      final (env, client) = await _scene(tester);
      final c = _panel(env);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      await _pumpExact(tester, c);
      final height = c.size.height;

      _room(tester, c);
      await tester.tap(_join);
      await _refresh(tester, c);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(_join, findsNothing);
      expect(find.descendant(of: _panelBar, matching: find.text('3 people')), findsOneWidget);
      expect(c.size.height, height);

      await tester.tap(_localMute);
      await _refresh(tester, c);
      expect(client.spy.calls, ['join 0', 'local-mute 0 true']);
      expect(tester.widget<KdIconButton>(_localMute).selected, isTrue);

      await tester.tap(_leave);
      await _refresh(tester, c);
      expect(client.spy.calls.last, 'leave 0');
      expect(_join, findsOneWidget);
      expect(c.size.height, height);
    });

    testWidgets('makes room for the question about the microphone and gives it back', (
      tester,
    ) async {
      final (env, client) = await _scene(tester);
      final c = _panel(env);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      await _flush(tester);
      await _pumpExact(tester, c);
      final height = c.size.height;

      _room(tester, c);
      await tester.tap(_join);
      await _refresh(tester, c);
      expect(find.text('Use your microphone for calls?'), findsOneWidget);
      expect(c.size.height, height + HostVoiceGroupZone.guideHeight);
      expect(tester.getSize(find.byKey(const ValueKey('host-voice-guide'))).height, 136);

      client.simulateMicrophonePermission(MicrophonePermission.granted);
      await tester.tap(find.byKey(const ValueKey('voice-mic-continue')));
      await _refresh(tester, c);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      expect(c.size.height, height);
    });

    for (final (name, language) in [('English', null), ('Chinese', 'zh')]) {
      for (final refused in [false, true]) {
        testWidgets(
          'fits the question about the microphone on the slim bar and the expanded panel in '
          '$name (${refused ? 'refused' : 'to be asked'})',
          (tester) async {
            final (env, client) = await _scene(tester);
            if (language != null) await env.useChineseAndDark(tester);
            final c = _panel(env);
            client.room
              ..simulateVoiceJoin(1)
              ..simulateVoiceJoin(2);
            client.simulateMicrophonePermission(
              refused ? MicrophonePermission.denied : MicrophonePermission.notDetermined,
            );
            await _flush(tester);
            await _pumpExact(tester, c);
            final slim = c.size.height;
            _room(tester, c);
            await tester.tap(_join);
            await _refresh(tester, c);
            // The window is exactly as high as the bar and the question ask: nothing
            // overflows, and nothing was cut off.
            expect(c.size.height, slim + HostVoiceGroupZone.guideHeight);
            expect(find.byKey(const ValueKey('host-voice-guide')), findsOneWidget);

            c.toggleCollapsed();
            _room(tester, c);
            await _refresh(tester, c);
            final box = HostVoiceGroupZone.heightOf(
              c.voiceDesktop!,
              maxRows: HostVoiceGroupZone.panelRows,
              guided: true,
            );
            expect(tester.getSize(_panelZone).height, box);
            expect(find.byKey(const ValueKey('host-voice-guide')), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets('lists the people on the expanded panel, in the room the window gives it', (
      tester,
    ) async {
      final (env, client) = await _scene(tester, controllers: 3);
      final c = _panel(env);
      c.toggleCollapsed();
      await _flush(tester);
      final before = c.size.height;
      await _pumpExact(tester, c);

      _room(tester, c);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(3);
      await _refresh(tester, c);
      final box = HostVoiceGroupZone.heightOf(
        c.voiceDesktop!,
        maxRows: HostVoiceGroupZone.panelRows,
      );
      expect(c.size.height, before + HostPanelController.voiceGroupGap + box);
      expect(tester.getSize(_panelZone).height, box);

      expect(find.descendant(of: _panelZone, matching: find.text('3 people')), findsOneWidget);
      for (final id in [1, 2, 3]) {
        expect(_row(id), findsOneWidget);
      }
      expect(_localOut, findsOneWidget);
      expect(_join, findsOneWidget);
      // The one-to-one buttons are gone from the header.
      expect(_callButton, findsNothing);

      // This computer joins: its line replaces the sentence, a little shorter.
      _room(tester, c);
      await tester.tap(_join);
      await _refresh(tester, c);
      expect(_row(0), findsOneWidget);
      expect(_localOut, findsNothing);
      final inBox = HostVoiceGroupZone.heightOf(
        c.voiceDesktop!,
        maxRows: HostVoiceGroupZone.panelRows,
      );
      // Four people are listed now, this computer's line first.
      expect(tester.getSize(_panelZone).height, inBox);
      expect(c.size.height, before + HostPanelController.voiceGroupGap + inBox);
      expect(find.byKey(const ValueKey('host-voice-more')), findsNothing);

      // The call ends: the window is as it was.
      _room(tester, c);
      client.room
        ..simulateVoiceLeave(0)
        ..simulateVoiceLeave(1)
        ..simulateVoiceLeave(2)
        ..simulateVoiceLeave(3);
      await _refresh(tester, c);
      expect(c.size.height, before);
      expect(_panelZone, findsNothing);
    });

    testWidgets('lists the first few people and counts the rest', (tester) async {
      final (env, client) = await _scene(tester, controllers: 6);
      final c = _panel(env);
      c.toggleCollapsed();
      await _flush(tester);
      final before = c.size.height;
      await _pumpExact(tester, c);
      _room(tester, c);
      for (var id = 1; id <= 6; id++) {
        client.room.simulateVoiceJoin(id);
      }
      client.room.simulateVoiceJoin(0);
      await _refresh(tester, c);

      expect(find.descendant(of: _panelZone, matching: find.text('7 people')), findsOneWidget);
      // This computer and three controllers; three more are in the last line.
      expect(_row(0), findsOneWidget);
      for (final id in [1, 2, 3]) {
        expect(_row(id), findsOneWidget);
      }
      expect(_row(4), findsNothing);
      expect(find.text('3 more people'), findsOneWidget);
      final box = HostVoiceGroupZone.heightOf(
        c.voiceDesktop!,
        maxRows: HostVoiceGroupZone.panelRows,
      );
      expect(tester.getSize(_panelZone).height, box);
      expect(c.size.height, before + HostPanelController.voiceGroupGap + box);
    });

    testWidgets('joins through the desktop, whichever controller is selected', (tester) async {
      final (env, client) = await _scene(tester);
      final c = _panel(env);
      c.toggleCollapsed();
      c.select('host-2');
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      await _pumpExact(tester, c);
      _room(tester, c);
      await tester.tap(_join);
      await _refresh(tester, c);
      expect(client.spy.calls, ['join 0']);
      expect(client.room.state.byId(0)!.inVoice, isTrue);
      for (final id in ['host-1', 'host-2']) {
        expect(env.client.sessionVoice(id, hosted: true).state!.phase, VoicePhase.idle);
      }
    });

    testWidgets('is as it was with one controller', (tester) async {
      final (env, _) = await _scene(tester, controllers: 1);
      final c = _panel(env);
      await _flush(tester);
      expect(c.size.height, HostPanelController.collapsedHeight);
      expect(c.voiceDesktop, isNull);
      await _pumpExact(tester, c);
      expect(_panelBar, findsNothing);
      expect(_callButton, findsOneWidget);
      c.toggleCollapsed();
      // The note that some switches are outside what was approved is part of it.
      expect(
        c.size.height,
        HostPanelController.expandedHeight + HostPanelController.outsideNoteHeight,
      );
      await _pumpExact(tester, c);
      expect(_panelZone, findsNothing);
      expect(_callButton, findsOneWidget);
    });
  });

  group('in Chinese', () {
    testWidgets('says it all in the words of the table', (tester) async {
      final (env, client) = await _scene(tester, controllers: 3);
      await env.useChineseAndDark(tester);
      await _card(tester, size: const Size(360, 1100));
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(3);
      await _flush(tester);
      expect(find.descendant(of: _cardZone, matching: find.text('语音')), findsOneWidget);
      expect(find.descendant(of: _cardZone, matching: find.text('3 人')), findsOneWidget);
      expect(find.text('远程参与者之间正在通话，本机未加入'), findsOneWidget);
      expect(find.text('加入'), findsOneWidget);
      expect(_statusOf(tester, 1), '在语音中');
      expect(find.byTooltip('静音 Mia Chen'), findsOneWidget);

      client.room
        ..simulateVoiceLevel(2, 0.05)
        ..simulateVoiceMute(3, true);
      await _flush(tester);
      expect(_statusOf(tester, 2), '正在说话');
      expect(_statusOf(tester, 3), '已静音');
      expect(find.byTooltip('林悦 已静音，对方可以自己取消静音'), findsOneWidget);

      client.room.simulateVoiceJoin(0);
      await _flush(tester);
      expect(find.descendant(of: _row(0), matching: find.text('本机')), findsOneWidget);
      expect(_statusOf(tester, 0), '在语音中');
      expect(find.byTooltip('静音'), findsOneWidget);
      expect(find.byTooltip('退出语音'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('for a screen reader', () {
    testWidgets('reads every line as the name and what they do, and the buttons by their job', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final (_, client) = await _scene(tester, controllers: 3);
      await _card(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceJoin(3)
        ..simulateVoiceJoin(0);
      await _flush(tester);
      client.room
        ..simulateVoiceLevel(2, 0.05)
        ..simulateVoiceMute(3, true);
      await _flush(tester);

      expect(find.bySemanticsLabel('Voice, 4 people'), findsOneWidget);
      expect(find.bySemanticsLabel('This computer, In the call'), findsOneWidget);
      expect(find.bySemanticsLabel('Mia Chen, In the call'), findsOneWidget);
      expect(find.bySemanticsLabel('Ben Okafor, Talking'), findsOneWidget);
      expect(find.bySemanticsLabel('林悦, Muted'), findsOneWidget);
      expect(find.bySemanticsLabel('Mute Mia Chen'), findsOneWidget);
      expect(find.bySemanticsLabel('Ben Okafor is muted and can unmute themselves'), findsNothing);
      expect(find.bySemanticsLabel('林悦 is muted and can unmute themselves'), findsOneWidget);
      expect(find.bySemanticsLabel('Leave voice'), findsOneWidget);

      client.room.simulateVoiceLeave(0);
      await _flush(tester);
      expect(
        find.bySemanticsLabel('Remote participants are on a call. This computer has not joined'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Join voice'), findsOneWidget);
      handle.dispose();
    });
  });

  group('for a screen reader on the slim bar', () {
    testWidgets('reads the line as the title and its count, and the buttons by their job', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final (env, client) = await _scene(tester);
      final c = _panel(env);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2);
      await _flush(tester);
      await _pumpExact(tester, c);
      expect(find.bySemanticsLabel('Voice, 2 people'), findsOneWidget);
      expect(find.bySemanticsLabel('Join voice'), findsOneWidget);

      _room(tester, c);
      client.room.simulateVoiceJoin(0);
      await _refresh(tester, c);
      expect(find.bySemanticsLabel('Voice, 3 people'), findsOneWidget);
      expect(find.bySemanticsLabel('This computer is in the call'), findsOneWidget);
      expect(find.bySemanticsLabel('Mute microphone'), findsOneWidget);
      expect(find.bySemanticsLabel('Leave voice'), findsOneWidget);
      handle.dispose();
    });
  });

  group('with fewer animations asked for', () {
    testWidgets('settles while somebody talks', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (_, client) = await _scene(tester);
      client.room
        ..simulateVoiceJoin(1)
        ..simulateVoiceJoin(2)
        ..simulateVoiceLevel(1, 0.05);
      await _flush(tester);
      final collaboration = HostCollaboration.of(client)!;
      await pumpApp(
        tester,
        HostVoiceGroupZone(
          collaboration: collaboration,
          desktop: collaboration.desktops.single,
        ),
        size: const Size(420, 400),
      );
      expect(_statusOf(tester, 1), 'Talking');
      expect(find.byKey(const ValueKey('speaking-halo')), findsOneWidget);
      expect(_wave, findsOneWidget);
      // A ring that breathes, or a wave that sways, would keep this from ever settling.
      await tester.pumpAndSettle();
    });
  });

  group('the card in the narrowest window', () {
    for (final (name, language) in [('English', null), ('Chinese', 'zh')]) {
      testWidgets('fits in 320 points in $name, with everybody listed', (tester) async {
        final (env, client) = await _scene(tester, controllers: 4);
        if (language != null) await env.useChineseAndDark(tester);
        await _card(tester, size: const Size(320, 1400));
        for (var id = 0; id <= 4; id++) {
          client.room.simulateVoiceJoin(id);
        }
        client.room
          ..simulateVoiceLevel(2, 0.05)
          ..simulateVoiceMute(3, true);
        await _flush(tester);
        expect(tester.takeException(), isNull);
        client.room.simulateVoiceLeave(0);
        await _flush(tester);
        expect(tester.takeException(), isNull);
        expect(_localOut, findsOneWidget);
      });
    }
  });
}
